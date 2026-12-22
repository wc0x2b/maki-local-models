-- Runs `maki index` on a file and keeps the outline until the file changes.

local M = {}

local INDEX_TIMEOUT_MS = 10000

-- An outline for each path, with the mtime of the file that it came from.
local cache = {}

-- On Linux this is the maki that runs the plugin, so the outline comes from
-- the same index plugin that the model has.
local function maki_command()
  if maki.fs.metadata("/proc/self/exe") then
    return "/proc/self/exe"
  end
  return "maki"
end

local function run(path)
  local lines = {}
  local id, err = maki.fn.jobstart({ maki_command(), "index", path }, {
    on_stdout = function(_, line)
      lines[#lines + 1] = line
    end,
  })
  if not id then
    return nil, err
  end
  local result, wait_err = maki.fn.jobwait(id, INDEX_TIMEOUT_MS)
  if not result then
    return nil, wait_err
  end
  if result.exit_code ~= 0 then
    return nil, "exit code " .. tostring(result.exit_code)
  end
  local text = table.concat(lines, "\n")
  if text == "" then
    return nil, "no outline"
  end
  return text
end

--- The outline of `path`, or nil and a reason.
function M.outline(path)
  local meta = maki.fs.metadata(path)
  if not meta or not meta.is_file then
    return nil, "not a file"
  end
  local hit = cache[path]
  if hit and hit.mtime == meta.mtime then
    return hit.text
  end
  local text, err = run(path)
  if not text then
    return nil, err
  end
  cache[path] = { mtime = meta.mtime, text = text }
  return text
end

--- Forgets all outlines. For tests.
function M.clear()
  cache = {}
end

return M
