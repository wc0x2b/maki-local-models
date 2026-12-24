-- Tests for the package entry module. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")

local case = th.case
local eq = th.eq

local MODULES = { "maki_local_models", "loop_guard", "failure_memory", "session_notes", "crate_guard", "env_listing" }

-- Loads the entry module again, with a new fake `maki` global.
local function load_entry()
  local fake = th.fake_maki()
  for _, name in ipairs(MODULES) do
    package.loaded[name] = nil
  end
  return fake, require("maki_local_models")
end

local TEST = { command = "cargo test" }

-- The loop_guard layer. setup requires loop_guard first, so its layer is
-- the first one, and later plugins add their own layers after it.
local function guard_layer(fake)
  return fake.layers["tool.*.input"][1]
end

-- With the default options, the 5th identical call is the 3rd blocked call
-- in a row: a nudge, then two halts.
local function stuck(fake)
  local ctx = { origin = "model", session_id = "s1", tool = "bash", tool_kind = "execute" }
  local last_value, last_answer
  for _ = 1, 5 do
    last_value, last_answer = guard_layer(fake)(th.passthrough, TEST, ctx)
  end
  return last_value, last_answer
end

case("setup starts all five plugins", function()
  local fake, entry = load_entry()
  entry.setup()
  assert(fake.slots["tool.*.input"], "loop_guard slot")
  assert(fake.tools.notes, "session_notes tool")
  for _, name in ipairs(MODULES) do
    assert(package.loaded[name], name .. " loaded")
  end
end)

case("the default compacts a stuck session", function()
  local fake, entry = load_entry()
  entry.setup()
  stuck(fake)
  eq(#fake.compactions, 1, "compactions")
end)

case("loop_guard options replace the defaults", function()
  local fake, entry = load_entry()
  entry.setup({ loop_guard = { stuck_action = "ask" } })
  local _, answer = stuck(fake)
  eq(type(answer), "table", "ask table")
  eq(#fake.compactions, 0, "no compaction")
end)

case("an option keeps the other defaults", function()
  local fake, entry = load_entry()
  entry.setup({ loop_guard = { max_nudges = 0 } })
  local ctx = { origin = "model", session_id = "s1", tool = "bash", tool_kind = "execute" }
  guard_layer(fake)(th.passthrough, TEST, ctx)
  guard_layer(fake)(th.passthrough, TEST, ctx)
  local _, reason = guard_layer(fake)(th.passthrough, TEST, ctx)
  assert(reason:find("blocked until a file changes", 1, true), "repeats halt kept: " .. tostring(reason))
end)

case("build_on_edit and write_nudge start only when asked", function()
  local function output_layers(opts)
    local fake, entry = load_entry()
    entry.setup(opts)
    return #(fake.layers["tool.*.output"] or {})
  end
  local default = output_layers()
  eq(output_layers({ build_on_edit = false }), default, "false")
  eq(output_layers({ build_on_edit = true }), default + 1, "true")
  eq(output_layers({ build_on_edit = { timeout_secs = 5 }, write_nudge = true }), default + 2, "both")
end)

case("read_limit starts only when asked", function()
  for _, asked in ipairs({ false, true }) do
    local fake, entry = load_entry()
    package.loaded["read_limit"] = nil
    entry.setup({ read_limit = asked })
    eq(fake.layers["tool.read.input"] ~= nil, asked)
  end
end)

case("an unknown key is refused", function()
  local _, entry = load_entry()
  local ok, err = pcall(entry.setup, { loop_gaurd = {} })
  eq(ok, false)
  assert(tostring(err):find("unknown key loop_gaurd", 1, true), tostring(err))
end)

case("a bad loop_guard option is refused", function()
  local _, entry = load_entry()
  eq(pcall(entry.setup, { loop_guard = { stuck_action = "stop" } }), false)
end)

case("setup does not change the defaults table", function()
  local _, entry = load_entry()
  entry.setup({ loop_guard = { stuck_action = "block" } })
  eq(entry.DEFAULTS.loop_guard.stuck_action, "compact")
end)

th.finish()
