-- Fills in a read call's missing offset and limit, and turns numbers that
-- came as text into numbers.
--
-- Inkling 2 Mini often calls read with only a path, or with an offset and no
-- limit. read requires limit (and offset, once maki makes it required), so
-- 18 of its 148 read calls in one A/B round failed with "invalid parameter
-- 'limit': required", and each failure cost a call. maki runs this layer
-- before it checks the input, so the call then runs.

-- A read with no limit gets as many lines as the local profile shows of a
-- tool result.
local DEFAULT_LIMIT = 300

local M = {}

--- A copy of a read input with defaults for a missing offset or limit, and
--- numbers in place of numeric text. nil when nothing changes.
function M.fill(input)
  if type(input) ~= "table" then
    return nil
  end
  local out, changed = {}, false
  for k, v in pairs(input) do
    out[k] = v
  end
  for _, key in ipairs({ "offset", "limit" }) do
    if type(out[key]) == "string" and tonumber(out[key]) then
      out[key] = math.floor(tonumber(out[key]))
      changed = true
    end
  end
  if out.offset == nil then
    out.offset = 1
    changed = true
  end
  if out.limit == nil then
    out.limit = DEFAULT_LIMIT
    changed = true
  end
  return changed and out or nil
end

M.DEFAULT_LIMIT = DEFAULT_LIMIT

if maki and maki.api then
  maki.api.set_slot("tool.read.input", function(prev, input, ctx)
    local filled = ctx.origin == "model" and M.fill(input)
    return prev(filled or input, ctx)
  end)
end

return M
