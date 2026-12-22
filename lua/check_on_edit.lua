-- Runs `cargo check` after each call that changes Rust code, and adds the
-- errors and warnings to the result of that call.
--
-- Inkling 2 Mini reads and searches until it is sure, and then writes. On the
-- small bench tasks it ran a build before its first edit in 27% of runs
-- (Qwen3.6-35B-A3B: 62%), made 1 edit-then-build cycle a run (Qwen: 2), and
-- wrote 92% of its changes as whole files (Qwen: 9%). SWE-agent runs a linter
-- on each edit for the same reason: the compiler answers at once, with no
-- extra call.

local policy = require("check_on_edit.policy")

-- A first check can compile the dependencies.
local CHECK_TIMEOUT_MS = 120000

local LABEL = "check_on_edit"

local M = {}

local function resolve(path, cwd)
  if path:sub(1, 1) == "/" then
    return path
  end
  return cwd .. "/" .. path
end

local function has_manifest(dir)
  local meta = maki.fs.metadata(dir .. "/Cargo.toml")
  return meta ~= nil and meta.is_file
end

--- Runs cargo check in `root`. Gives the exit code and the output lines, or nil and a reason.
function M.run_check(root)
  local lines = {}
  local function keep(_, line)
    lines[#lines + 1] = line
  end
  local id, err = maki.fn.jobstart({ "cargo", "check", "--quiet", "--message-format", "short" },
    { cwd = root, on_stdout = keep, on_stderr = keep })
  if not id then
    return nil, err
  end
  local result, wait_err = maki.fn.jobwait(id, CHECK_TIMEOUT_MS)
  if not result then
    return nil, wait_err
  end
  return result.exit_code, lines
end

--- The note for a call, or nil when the call does not change Rust code.
function M.note_for(tool, input, cwd)
  local path = policy.written(tool, input)
  if not path or not cwd then
    return nil
  end
  local start = cwd
  if path ~= "" then
    start = resolve(path, cwd):match("^(.*)/[^/]+$") or cwd
  end
  local root = policy.crate_root(start, cwd, has_manifest)
  if not root then
    return nil
  end
  local code, lines = M.run_check(root)
  if not code then
    maki.log.warn(LABEL .. ": cargo check did not run: " .. tostring(lines))
    return nil
  end
  return policy.note(code, lines)
end

if maki and maki.api then
  maki.api.set_slot("tool.*.output", function(prev, out, ctx)
    local result = prev(out, ctx)
    if ctx.origin ~= "model" or ctx.receipt or type(result) ~= "table"
        or result.is_error or type(result.text) ~= "string" then
      return result
    end
    local ok, note = pcall(M.note_for, ctx.tool, ctx.input, maki.uv.cwd())
    if not ok then
      maki.log.warn(LABEL .. ": " .. tostring(note))
      return result
    end
    if note then
      result.text = result.text .. "\n\n" .. note
      maki.log.info(LABEL .. ": added a note of " .. #note .. " characters")
    end
    return result
  end)
end

return M
