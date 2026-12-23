-- Builds the project after each call that changes source code, and adds the
-- result to that call.
--
-- Each project has its own build, so the plugin does not guess the command.
-- It learns the command when the model runs a build, and until then it tells
-- the model that the change is not built. SWE-agent runs a linter on each
-- edit for the same reason: the answer comes with no extra call.

local command_finder = require("build_on_edit.command")
local source = require("build_on_edit.source")
local note = require("build_on_edit.note")

local LABEL = "build_on_edit"
local DEFAULT_TIMEOUT_SECS = 60

-- The model can need some files before a build makes sense, so the plugin
-- does not repeat the "not built" note on each change.
local CHANGES_BETWEEN_NOTES = 4

-- Texts of a bash result that show that the command itself is wrong.
local NOT_A_BUILD = {
  "command not found", "No such file or directory\n?$", "No rule to make target", "No targets specified",
  "does not contain recipe", "No justfile found", "could not find `Cargo.toml`",
}

local M = {}

local function resolve(path, cwd)
  if not path or path == "." then
    return cwd
  end
  return path:sub(1, 1) == "/" and path or (cwd .. "/" .. path)
end

local function is_wrong_command(text)
  for _, pattern in ipairs(NOT_A_BUILD) do
    if text:find(pattern) then
      return true
    end
  end
  return false
end

--- The command that the user set for `cwd`: that of the longest directory
--- in `commands` that holds `cwd`. false turns the plugin off there.
function M.configured(commands, cwd)
  local best, best_dir = nil, ""
  for dir, command in pairs(commands) do
    local holds = cwd == dir or cwd:sub(1, #dir + 1) == dir .. "/"
    if holds and #dir > #best_dir then
      best, best_dir = command, dir
    end
  end
  return best, best_dir
end

local function run(build, timeout_secs)
  local lines = {}
  local function keep(_, line)
    lines[#lines + 1] = line
  end
  local id, err = maki.fn.jobstart({ "bash", "-c", build.command },
    { cwd = build.dir, on_stdout = keep, on_stderr = keep })
  if not id then
    return nil, err
  end
  local result = maki.fn.jobwait(id, timeout_secs * 1000)
  if not result then
    maki.fn.jobstop(id)
    return nil, "timeout"
  end
  return result.exit_code, lines
end

local function new_session()
  return { build = nil, slow = {}, changes = 0 }
end

--- Starts the plugin. {opts}: `commands`, a table from a project directory
--- to its build command (or false for no builds there), and `timeout_secs`.
function M.setup(opts)
  opts = opts or {}
  local commands = opts.commands or {}
  local timeout_secs = opts.timeout_secs or DEFAULT_TIMEOUT_SECS
  local sessions = {}

  local function learn(session, input, text, cwd)
    local found = command_finder.find(input.command)
    if not found or is_wrong_command(text) then
      return false
    end
    local start = resolve(input.workdir, cwd)
    session.build = { command = found.command, dir = resolve(found.dir, start) }
    return true
  end

  local function note_for(ctx, text)
    local cwd = maki.uv.cwd()
    if not cwd then
      return nil
    end
    local set_command, set_dir = M.configured(commands, cwd)
    if set_command == false then
      return nil
    end
    local key = ctx.session_id or ""
    sessions[key] = sessions[key] or new_session()
    local session = sessions[key]

    if ctx.tool == "bash" and type(ctx.input) == "table" and type(ctx.input.command) == "string"
        and learn(session, ctx.input, text, cwd) then
      -- The call has the build result in its own output.
      return nil
    end
    if not source.is_changed_by(ctx.tool, ctx.input, cwd) then
      return nil
    end

    local build = set_command and { command = set_command, dir = set_dir } or session.build
    if not build then
      session.changes = session.changes + 1
      return session.changes % CHANGES_BETWEEN_NOTES == 1 and note.not_built() or nil
    end
    if session.slow[build.command] then
      return nil
    end
    local code, lines = run(build, timeout_secs)
    if code then
      return note.result(build.command, code, lines)
    end
    if lines == "timeout" then
      session.slow[build.command] = true
      return note.too_slow(build.command, timeout_secs)
    end
    maki.log.warn(LABEL .. ": the build did not start: " .. tostring(lines))
    return nil
  end

  maki.api.set_slot("tool.*.output", function(prev, out, ctx)
    local result = prev(out, ctx)
    if ctx.origin ~= "model" or ctx.receipt or type(result) ~= "table" or type(result.text) ~= "string" then
      return result
    end
    -- A failed build is still a build to learn, but a failed edit changed nothing.
    if result.is_error and ctx.tool ~= "bash" then
      return result
    end
    local ok, text = pcall(note_for, ctx, result.text)
    if not ok then
      maki.log.warn(LABEL .. ": " .. tostring(text))
    elseif text then
      result.text = result.text .. "\n\n" .. text
      maki.log.info(LABEL .. ": added a note of " .. #text .. " characters")
    end
    return result
  end)
end

return M
