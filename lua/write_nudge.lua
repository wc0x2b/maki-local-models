-- Tells the model to write a first version when it has made many calls since
-- the last user message and changed no source code.
--
-- Inkling 2 Mini reads until it is sure. build_on_edit acts only after the
-- first change, so it cannot make that change come sooner.

local source = require("build_on_edit.source")

local LABEL = "write_nudge"
local DEFAULT_EVERY = 8

local M = {}

function M.text(calls)
  return "[write_nudge] " .. calls .. " calls and no code change yet. If this task needs a code change, "
    .. "write a first version now, then build it. The build shows what is wrong."
end

--- Starts the plugin. {opts}: `every`, the number of calls between notes.
function M.setup(opts)
  local every = opts and opts.every or DEFAULT_EVERY
  local calls = {}

  maki.api.set_slot("agent.user_message", function(prev, message, ctx)
    calls[ctx and ctx.session_id or ""] = 0
    return prev(message, ctx)
  end)

  maki.api.set_slot("tool.*.output", function(prev, out, ctx)
    local result = prev(out, ctx)
    if ctx.origin ~= "model" or ctx.receipt or type(result) ~= "table" or type(result.text) ~= "string" then
      return result
    end
    local key = ctx.session_id or ""
    local count = calls[key] or 0
    if count == "changed" then
      return result
    end
    local cwd = maki.uv.cwd()
    if cwd and not result.is_error and source.is_changed_by(ctx.tool, ctx.input, cwd) then
      calls[key] = "changed"
      return result
    end
    count = count + 1
    calls[key] = count
    if count % every == 0 then
      result.text = result.text .. "\n\n" .. M.text(count)
      maki.log.info(LABEL .. ": added a note after " .. count .. " calls")
    end
    return result
  end)
end

return M
