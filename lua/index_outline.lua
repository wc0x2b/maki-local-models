-- Adds the outline of a large source file to the first `read` of it.
--
-- Maki tells the model to run `index` on a file before it reads it, but in
-- 221 sessions the models made 106 index calls and 794 read calls. 97% of
-- the reads had an offset: the model took line numbers from grep, from
-- compiler errors or from an earlier read, and then read the file one range
-- after the next. Small models seldom act on a hint in the tool output, as
-- crate_guard found, so this plugin does not ask the model to call index.
-- It runs index itself and adds the outline to the read result.

local policy = require("index_outline.policy")
local index_runner = require("index_runner")

-- Tools that change a file named by their `path` input.
local EDIT_TOOLS = {
  edit = true,
  write = true,
  multiedit = true,
  edit_lines = true,
  insert_lines = true,
}

local sessions = {}

local function session_policy(id)
  local p = sessions[id]
  if not p then
    p = policy.new()
    sessions[id] = p
  end
  return p
end

local trigger = policy.Trigger.FIRST_READ

-- A read from line 1 has no offset, or offset 1.
local function has_offset(input)
  local offset = tonumber(input.offset)
  return offset ~= nil and offset ~= 1
end

local function input_path(ctx)
  return type(ctx.input) == "table" and ctx.input.path or nil
end

maki.api.set_slot("tool.*.output", function(prev, out, ctx)
  local result = prev(out, ctx)
  -- A receipt of a call moved to the background is not its result.
  if ctx.origin ~= "model" or ctx.receipt or type(result) ~= "table"
      or result.is_error or type(result.text) ~= "string" then
    return result
  end
  local path = input_path(ctx)
  if type(path) ~= "string" then
    return result
  end
  local p = session_policy(ctx.session_id)
  if ctx.tool == "index" then
    p:mark(path)
    return result
  end
  if EDIT_TOOLS[ctx.tool] then
    p:forget(path)
    return result
  end
  if ctx.tool ~= "read" then
    return result
  end

  local source = maki.fs.read(path)
  if not source then
    return result
  end
  local line_count = policy.count_lines(source)
  if not p:wants(path, line_count) or (trigger == policy.Trigger.NO_OFFSET and has_offset(ctx.input)) then
    return result
  end
  local outline, err = index_runner.outline(path)
  if not outline then
    maki.log.warn("index_outline: no outline for " .. path .. ": " .. tostring(err))
    return result
  end
  p:mark(path)
  maki.log.info("index_outline: added the outline of " .. path)
  local note = policy.note(path, line_count, outline)
  if trigger == policy.Trigger.NO_OFFSET then
    -- The model read from the top because it did not know where to look, so
    -- it gets the outline before the lines.
    result.text = note:gsub("^%s+", "") .. "\n\n" .. result.text
  else
    result.text = result.text .. note
  end
  return result
end)

maki.api.create_autocmd("CompactionDone", {
  callback = function(ev)
    local p = sessions[ev.data.session_id]
    if p then
      p:forget_all()
    end
  end,
})

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    sessions[ev.data.session_id] = nil
  end,
})

local M = {}

--- Sets when a read gets the outline, for example
--- `require("index_outline").setup({ trigger = "no_offset" })`. The default,
--- "first_read", adds it to the first large read of each file.
function M.setup(opts)
  local value = (opts or {}).trigger or policy.Trigger.FIRST_READ
  if not policy.is_trigger(value) then
    error("index_outline: trigger must be first_read or no_offset, not " .. tostring(value))
  end
  trigger = value
end

return M
