-- Tells the agent when `cargo check` does not compile files that it wrote,
-- because no `mod` line names them.
--
-- In the squashfs_v2 bench, the runs that failed wrote 2000 or more lines in
-- a new module and never added its `mod` line. `cargo check` gave them no
-- errors, so they read the reference again and again to check the code by
-- eye. An AGENTS.md rule did not change this, so this plugin puts a note in
-- front of the result of each tool call that can write files.
--
-- In the bench, the model did not act on the note: it reads the tool output
-- and goes on with its plan. It does act on errors. Thus after
-- BLOCK_AFTER_NOTES notes, the plugin refuses each write into the module
-- until its `mod` line is there.

local detector = require("crate_guard.detector")

-- Tools that can make or change a file. bash is here, because small models
-- often write files with `cp`, heredocs and scripts.
local WRITE_TOOLS = {
  bash = true,
  edit = true,
  write = true,
  multiedit = true,
  edit_lines = true,
  insert_lines = true,
}

-- Calls between two notes about the same missing `mod` line.
local REPEAT_AFTER_CALLS = 5

-- Notes about a missing `mod` line before writes into its module are refused.
local BLOCK_AFTER_NOTES = 2

-- How deep to look for Cargo.toml files: the root crate and the members of a
-- flat workspace. A deeper walk would list target/.
local CRATE_DEPTH = 2

local function join(dir, name)
  if dir == "" then
    return name
  end
  if name == "" then
    return dir
  end
  return dir .. "/" .. name
end

--- The crate directories under `cwd`, relative to it. "" is `cwd` itself.
local function crate_dirs(cwd)
  local entries = maki.fs.dir(cwd, { depth = CRATE_DEPTH })
  local dirs = {}
  for _, entry in ipairs(entries or {}) do
    local name, kind = entry[1], entry[2]
    if kind == "file" then
      if name == "Cargo.toml" then
        dirs[#dirs + 1] = ""
      else
        local dir = name:match("^([^/]+)/Cargo%.toml$")
        if dir and dir ~= "target" then
          dirs[#dirs + 1] = dir
        end
      end
    end
  end
  table.sort(dirs)
  return dirs
end

--- The missing `mod` lines of all crates under `cwd`, with paths relative to `cwd`.
local function scan(cwd)
  local found = {}
  for _, crate in ipairs(crate_dirs(cwd)) do
    local src = join(join(cwd, crate), "src")
    local entries = maki.fs.dir(src, { depth = 16 })
    if entries then
      local files = {}
      for _, entry in ipairs(entries) do
        if entry[2] == "file" and entry[1]:match("%.rs$") then
          files[#files + 1] = entry[1]
        end
      end
      local function read(file)
        return (maki.fs.read(src .. "/" .. file))
      end
      local prefix = join(crate, "src")
      for _, missing in ipairs(detector.find_missing(files, read)) do
        found[#found + 1] = {
          parent = prefix .. "/" .. missing.parent,
          name = missing.name,
          target = prefix .. "/" .. missing.target,
          files = missing.files,
        }
      end
    end
  end
  return found
end

local function key_of(item)
  return item.parent .. "\0" .. item.name
end

local function problem_of(item)
  return string.format("`cargo check` does not compile %s (%d %s), because %s has no `mod %s;`.",
    item.target, item.files, item.files == 1 and "file" or "files", item.parent, item.name)
end

local function note_for(missing)
  local lines = {}
  for _, item in ipairs(missing) do
    lines[#lines + 1] = "crate_guard: " .. problem_of(item)
      .. " Add that line now, with the same `#[cfg]` as the modules next to it. "
      .. "Then run `cargo check` and fix the errors."
  end
  return table.concat(lines, "\n")
end

local function refusal_for(item)
  return "crate_guard: This call was not run. " .. problem_of(item)
    .. string.format(" Add `mod %s;` to %s before you write more code in %s. ",
      item.name, item.parent, item.target)
    .. "Then run `cargo check` and fix the errors."
end

local sessions = {}

local function session_state(session_id)
  local state = sessions[session_id]
  if not state then
    state = { calls = 0, noted_at = {}, notes = {}, missing = {} }
    sessions[session_id] = state
  end
  return state
end

--- Keeps the counts of the items that are still missing, and drops the others.
local function remember(state, missing)
  local still = {}
  for _, item in ipairs(missing) do
    still[key_of(item)] = true
  end
  for key in pairs(state.notes) do
    if not still[key] then
      state.notes[key] = nil
      state.noted_at[key] = nil
    end
  end
  state.missing = missing
end

--- The items that were not noted in the last REPEAT_AFTER_CALLS calls.
local function due(state, missing)
  local result = {}
  for _, item in ipairs(missing) do
    local key = key_of(item)
    local last = state.noted_at[key]
    if not last or state.calls - last >= REPEAT_AFTER_CALLS then
      state.noted_at[key] = state.calls
      state.notes[key] = (state.notes[key] or 0) + 1
      result[#result + 1] = item
    end
  end
  return result
end

--- True when `path` is `target` or a file under it. Both are relative to
--- the work directory; `path` can also be absolute.
local function path_in(path, target)
  local padded = "/" .. path
  if target:sub(-1) == "/" then
    return padded:find("/" .. target, 1, true) ~= nil
  end
  return padded:sub(-(#target + 1)) == "/" .. target
end

--- True when the call can write into the module of `item`. A bash command
--- that names the parent file can be the fix, so it is not counted.
local function writes_into(tool, input, item)
  if tool == "bash" then
    local command = type(input.command) == "string" and input.command or ""
    return command:find(item.target, 1, true) ~= nil
      and command:find(item.parent, 1, true) == nil
  end
  local path = input.path or input.file_path
  return type(path) == "string" and path_in(path, item.target)
end

--- The first item whose notes were ignored and whose module this call writes into.
local function blocked_by(state, tool, input)
  for _, item in ipairs(state.missing) do
    if (state.notes[key_of(item)] or 0) >= BLOCK_AFTER_NOTES and writes_into(tool, input, item) then
      return item
    end
  end
  return nil
end

maki.api.set_slot("tool.*.input", function(prev, input, ctx)
  if ctx.origin ~= "model" or not WRITE_TOOLS[ctx.tool] or type(input) ~= "table" then
    return prev(input, ctx)
  end
  local state = sessions[ctx.session_id]
  local item = state and blocked_by(state, ctx.tool, input)
  if item then
    maki.log.warn("crate_guard: refused a write into " .. item.target)
    return nil, refusal_for(item)
  end
  return prev(input, ctx)
end)

maki.api.set_slot("tool.*.output", function(prev, out, ctx)
  local result = prev(out, ctx)
  -- A receipt of a call moved to the background is not its result.
  if ctx.origin ~= "model" or ctx.receipt or not WRITE_TOOLS[ctx.tool]
      or type(result) ~= "table" or type(result.text) ~= "string" then
    return result
  end
  local cwd = maki.uv.cwd()
  if not cwd then
    return result
  end
  local state = session_state(ctx.session_id)
  state.calls = state.calls + 1
  local ok, missing = pcall(scan, cwd)
  if not ok then
    maki.log.warn("crate_guard: scan failed: " .. tostring(missing))
    return result
  end
  remember(state, missing)
  local items = due(state, missing)
  if #items > 0 then
    -- First, so that the model sees it before a long output.
    result.text = note_for(items) .. "\n\n" .. result.text
  end
  return result
end)

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    sessions[ev.data.session_id] = nil
  end,
})
