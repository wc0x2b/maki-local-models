-- Tests for write_nudge. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local case, eq = th.case, th.eq

local function start(opts)
  local fake = th.fake_maki()
  maki.uv = { cwd = function() return "/w" end }
  package.loaded["write_nudge"] = nil
  require("write_nudge").setup(opts)
  local env = {}
  function env.call(tool, input, session, result)
    return fake.layers["tool.*.output"][1](th.passthrough, result or { text = "ok" },
      { origin = "model", tool = tool, input = input, session_id = session or "s1" }).text
  end
  function env.user_message()
    fake.layers["agent.user_message"][1](th.passthrough, { text = "hi" }, { session_id = "s1" })
  end
  return env
end

local READ = { path = "a.c" }

case("a note comes at each multiple of `every`", function()
  local env = start({ every = 2 })
  for i = 1, 6 do
    eq(env.call("read", READ) ~= "ok", i % 2 == 0, "call " .. i)
  end
end)

case("the default is 8 calls", function()
  local env = start()
  for _ = 1, 7 do eq(env.call("read", READ), "ok") end
  assert(env.call("read", READ):find("8 calls", 1, true), "note at 8")
end)

case("no note after a change, until the next user message", function()
  local env = start({ every = 2 })
  env.call("write", READ)
  for _ = 1, 4 do eq(env.call("read", READ), "ok") end
  env.user_message()
  eq(env.call("read", READ), "ok")
  assert(env.call("read", READ) ~= "ok", "counts again")
end)

case("a failed write is not a change, and sessions stay apart", function()
  local env = start({ every = 2 })
  env.call("write", READ, "s1", { text = "bad", is_error = true })
  eq(env.call("read", READ, "s2"), "ok")
  assert(env.call("read", READ, "s1") ~= "ok", "s1 is at 2 calls")
end)

th.finish()
