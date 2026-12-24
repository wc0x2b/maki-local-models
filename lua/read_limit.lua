-- Fills in the `limit` of a read call that has none.
--
-- maki 0.8.0 needs `limit`, and Inkling 2 Mini gives only a path in its first
-- read calls. maki then refuses the calls, and the model loses a turn.

-- maki reads to the end of the file, up to its own output limits.
local WHOLE_FILE = 0

local M = {}

function M.setup()
  maki.api.set_slot("tool.read.input", function(prev, input, ctx)
    if type(input) == "table" and input.limit == nil then
      input.limit = WHOLE_FILE
    end
    return prev(input, ctx)
  end)
end

return M
