-- Tests for read_limit. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local case, eq = th.case, th.eq

local function filter(input)
  local fake = th.fake_maki()
  package.loaded["read_limit"] = nil
  require("read_limit").setup()
  return fake.layers["tool.read.input"][1](th.passthrough, input, { origin = "model", tool = "read" })
end

case("a call with no limit reads the whole file", function()
  local input = filter({ path = "a.c" })
  eq(input.limit, 0)
  eq(input.path, "a.c")
end)

case("the offset stays", function()
  local input = filter({ path = "a.c", offset = 40 })
  eq(input.offset, 40)
  eq(input.limit, 0)
end)

case("a given limit stays, also 0 and a bad one", function()
  for _, limit in ipairs({ 50, 0, -1, "all" }) do
    eq(filter({ path = "a.c", limit = limit }).limit, limit)
  end
end)

case("an input that is not a table goes on unchanged", function()
  eq(filter("a.c"), "a.c")
  eq(filter(nil), nil)
end)

th.finish()
