-- Tests for read_defaults. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")

local case = th.case
local eq = th.eq

local fake = th.load_plugin("read_defaults")
local plugin = package.loaded["read_defaults"]

case("fill adds a missing offset and limit", function()
  local out = plugin.fill({ path = "a.c" })
  eq(out.offset, 1, "offset")
  eq(out.limit, plugin.DEFAULT_LIMIT, "limit")
  eq(out.path, "a.c", "path kept")
  local only_limit = plugin.fill({ path = "a.c", offset = 495 })
  eq(only_limit.offset, 495, "given offset kept")
  eq(only_limit.limit, plugin.DEFAULT_LIMIT, "limit added")
  eq(plugin.fill({ path = "a.c", offset = -20 }).offset, -20, "negative offset kept")
end)

case("fill turns numeric text into numbers", function()
  local out = plugin.fill({ path = "a.c", offset = "120", limit = "61" })
  eq(out.offset, 120, "offset")
  eq(out.limit, 61, "limit")
  eq(math.type and math.type(out.limit) or type(out.limit), math.type and "integer" or "number", "type")
end)

case("fill leaves a full input and wrong input alone", function()
  eq(plugin.fill({ path = "a.c", offset = 1, limit = 50 }), nil, "nothing to change")
  eq(plugin.fill(nil), nil, "nil")
  eq(plugin.fill("x"), nil, "string")
  local out = plugin.fill({ path = "a.c", offset = "abc", limit = 5 })
  eq(out, nil, "text that is not a number is left for the tool to refuse")
end)

case("the layer fills model calls only", function()
  local layer = fake.slots["tool.read.input"]
  local seen
  layer(function(value)
    seen = value
    return value
  end, { path = "a.c" }, { origin = "model" })
  eq(seen.limit, plugin.DEFAULT_LIMIT, "model call filled")
  layer(function(value)
    seen = value
    return value
  end, { path = "a.c" }, { origin = "batch" })
  eq(seen.limit, nil, "batch call left alone")
end)

th.finish()
