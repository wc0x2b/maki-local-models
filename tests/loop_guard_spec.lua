-- Tests for loop_guard. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local detector = require("loop_guard.detector")
local Verdict = detector.Verdict

local case = th.case
local eq = th.eq

local READ = { path = "src/main.rs" }
local TEST = { command = "cargo test" }

-- canonical ------------------------------------------------------------

case("canonical ignores key insertion order", function()
  local a = { path = "x", offset = 1, limit = 5 }
  local b = {}
  b.limit = 5
  b.path = "x"
  b.offset = 1
  eq(detector.canonical(a), detector.canonical(b))
end)

case("canonical keeps string and number apart", function()
  local text = detector.canonical({ n = "1" })
  local number = detector.canonical({ n = 1 })
  assert(text ~= number, "'1' and 1 must differ")
end)

case("canonical handles nested tables and arrays", function()
  local a = { calls = { { tool = "read", input = { path = "a" } }, { tool = "grep" } } }
  local b = { calls = { { input = { path = "a" }, tool = "read" }, { tool = "grep" } } }
  eq(detector.canonical(a), detector.canonical(b))
  local c = { calls = { { tool = "grep" }, { tool = "read", input = { path = "a" } } } }
  assert(detector.canonical(a) ~= detector.canonical(c), "array order must matter")
end)

case("canonical ignores spaces at the ends of strings", function()
  eq(detector.canonical({ command = " cargo test\n" }), detector.canonical({ command = "cargo test" }))
  assert(detector.canonical({ command = "cargo  test" }) ~= detector.canonical({ command = "cargo test" }),
    "inner spaces must count")
end)

case("canonical quotes strings that hold separators", function()
  local a = detector.canonical({ a = "x,b=y" })
  local b = detector.canonical({ a = "x", b = "y" })
  assert(a ~= b, "separator in a value must not collide")
end)

-- Guard: normal inputs ---------------------------------------------------

case("distinct calls are allowed", function()
  local guard = detector.new()
  for i = 1, 50 do
    eq(guard:on_call("read", { path = "f" .. i }, "read"), Verdict.ALLOW, "call " .. i)
  end
end)

case("two identical calls are allowed", function()
  local guard = detector.new()
  eq(guard:on_call("read", READ, "read"), Verdict.ALLOW)
  eq(guard:on_call("read", READ, "read"), Verdict.ALLOW)
end)

case("third identical call gets a nudge, next one halts", function()
  local guard = detector.new()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.NUDGE)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
end)

case("repeats with other calls between them are found", function()
  local guard = detector.new()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("read", READ, "read")
  guard:on_call("bash", TEST, "execute")
  guard:on_call("read", READ, "read")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.NUDGE)
end)

case("an edit clears the window", function()
  local guard = detector.new()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("edit", { path = "a" }, "edit"), Verdict.ALLOW)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("test, edit, test cycles are allowed", function()
  local guard = detector.new()
  for i = 1, 20 do
    eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW, "test " .. i)
    eq(guard:on_call("edit", { path = "a", n = i }, "edit"), Verdict.ALLOW, "edit " .. i)
  end
end)

case("test, shell edit, test cycles are allowed", function()
  local guard = detector.new()
  for i = 1, 20 do
    eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW, "test " .. i)
    local edit = { command = "sed -i 's/a/b" .. i .. "/' src/lib.rs" }
    eq(guard:on_call("bash", edit, "execute"), Verdict.ALLOW, "edit " .. i)
  end
end)

case("a shell edit lifts a block in repeats scope", function()
  local guard = detector.new({ halt_scope = detector.HaltScope.REPEATS })
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.NUDGE)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
  guard:on_call("bash", { command = "python3 - <<'EOF'\nopen('a.rs', 'w').write(s)\nEOF" }, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("writes_files finds shell commands that change files", function()
  local writes = {
    "sed -i 's/a/b/' src/lib.rs",
    "sed -n 1p x && sed --in-place 's/a/b/' y",
    "perl -pi -e 's/a/b/' src/lib.rs",
    "cat > src/v2/mod.rs <<'EOF'\npub mod a;\nEOF",
    "echo 'pub mod v2;' >> src/lib.rs",
    "git diff > /tmp/d.txt",
    "cargo check 2>&1 | tee build.log",
    "mkdir -p src/v2 && touch src/v2/mod.rs",
    "mv a.rs b.rs",
    "cp -r src/v3 src/v2",
    "rm -rf target/tmp",
    "patch -p1 < fix.diff",
    "git apply fix.diff",
    "git checkout -- src/lib.rs",
    "git restore src/lib.rs",
    "git stash",
    "cargo fmt",
    "python3 -c \"import pathlib; pathlib.Path('a').write_text(s)\"",
    "python3 - <<'EOF'\nwith open('src/lib.rs', 'w') as f:\n    f.write(s)\nEOF",
  }
  for _, command in ipairs(writes) do
    eq(detector.writes_files("bash", { command = command }), true, command)
  end
end)

case("writes_files passes commands that only read", function()
  local reads = {
    "cargo check -p backhand --features v2 2>&1 | tail -50",
    "cargo test 2>/dev/null",
    "sed -n '1,80p' src/v3/inode.rs",
    "grep -rn 'fn read' src/v3 | head",
    "ls -la src && echo ===",
    "git diff --stat",
    "git log --oneline -3",
    "python3 -c \"print(1 if 2 > 1 else 0)\"",
    "find . -name '*.rs' -newer Cargo.toml",
    "xxd test.bin | head -20",
  }
  for _, command in ipairs(reads) do
    eq(detector.writes_files("bash", { command = command }), false, command)
  end
end)

case("writes_files is false for other tools and bad input", function()
  eq(detector.writes_files("read", { command = "rm -rf x" }), false)
  eq(detector.writes_files("bash", nil), false)
  eq(detector.writes_files("bash", {}), false)
  eq(detector.writes_files("bash", { command = 3 }), false)
end)

case("an edit does not give back a used nudge", function()
  local guard = detector.new()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.NUDGE)
  guard:on_call("edit", { path = "a" }, "edit")
  guard:on_call("read", READ, "read")
  guard:on_call("read", READ, "read")
  eq(guard:on_call("read", READ, "read"), Verdict.HALT)
end)

case("old calls fall out of the window", function()
  local guard = detector.new({ window = 4 })
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  for i = 1, 4 do
    guard:on_call("read", { path = "f" .. i }, "read")
  end
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("halt holds until reset", function()
  local guard = detector.new({ max_nudges = 0 })
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
  eq(guard:on_call("read", { path = "new" }, "read"), Verdict.HALT)
  eq(guard:on_call("edit", { path = "a" }, "edit"), Verdict.HALT)
  guard:reset()
  eq(guard:on_call("read", { path = "new" }, "read"), Verdict.ALLOW)
end)

case("same input on two tools is not a repeat", function()
  local guard = detector.new()
  guard:on_call("read", READ, "read")
  guard:on_call("index", READ, "read")
  eq(guard:on_call("list", READ, "read"), Verdict.ALLOW)
end)

-- Guard: unusual inputs --------------------------------------------------

case("nil input and nil kind are allowed", function()
  local guard = detector.new()
  eq(guard:on_call("tool_search", nil, nil), Verdict.ALLOW)
  eq(guard:on_call("tool_search", nil, nil), Verdict.ALLOW)
  eq(guard:on_call("tool_search", nil, nil), Verdict.NUDGE)
end)

case("max_repeats of 1 nudges on the first call", function()
  local guard = detector.new({ max_repeats = 1 })
  eq(guard:on_call("read", READ, "read"), Verdict.NUDGE)
end)

-- Guard: properties on random call sequences -----------------------------

local TOOLS = {
  { "read", "read" },
  { "bash", "execute" },
  { "grep", "search" },
  { "edit", "edit" },
}

local function random_call()
  local pick = TOOLS[math.random(#TOOLS)]
  return pick[1], { path = "f" .. math.random(3) }, pick[2]
end

case("property: verdicts follow the allowed order", function()
  math.randomseed(1995)
  for _ = 1, 2000 do
    local guard = detector.new({
      window = math.random(1, 10),
      max_repeats = math.random(2, 5),
      max_nudges = math.random(0, 3),
    })
    local nudges = 0
    local halted = false
    for _ = 1, 60 do
      local verdict = guard:on_call(random_call())
      if halted then
        eq(verdict, Verdict.HALT, "a halt must hold")
      end
      if verdict == Verdict.NUDGE then
        nudges = nudges + 1
      elseif verdict == Verdict.HALT then
        eq(nudges, guard.max_nudges, "halt only after all nudges")
        halted = true
      end
      assert(nudges <= guard.max_nudges, "too many nudges")
      assert(#guard.recent <= guard.window, "window overflow")
    end
  end
end)

case("property: model check against a plain list", function()
  math.randomseed(2026)
  for _ = 1, 2000 do
    local opts = { window = math.random(1, 10), max_repeats = math.random(2, 5), max_nudges = 1 }
    local guard = detector.new(opts)
    local recent = {}
    local nudges = 0
    local halted = false
    for _ = 1, 60 do
      local tool, input, kind = random_call()
      local expected
      if halted then
        expected = Verdict.HALT
      elseif kind == "edit" then
        recent = {}
        expected = Verdict.ALLOW
      else
        local key = tool .. input.path
        local seen = 0
        for _, k in ipairs(recent) do
          if k == key then
            seen = seen + 1
          end
        end
        if seen + 1 >= opts.max_repeats then
          if nudges >= opts.max_nudges then
            halted = true
            expected = Verdict.HALT
          else
            nudges = nudges + 1
            expected = Verdict.NUDGE
          end
        else
          recent[#recent + 1] = key
          if #recent > opts.window then
            table.remove(recent, 1)
          end
          expected = Verdict.ALLOW
        end
      end
      eq(guard:on_call(tool, input, kind), expected, "verdict")
    end
  end
end)

-- loop_guard: maki hooks, with a fake `maki` global ----------------------

local function load_plugin()
  return th.load_plugin("loop_guard")
end

local passthrough = th.passthrough

local function model_ctx(session_id)
  return { origin = "model", session_id = session_id, tool = "bash", tool_kind = "execute" }
end

local function call(fake, ctx)
  return fake.slots["tool.*.input"](passthrough, TEST, ctx)
end

case("plugin blocks the third call with a nudge, then halts", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  eq(call(fake, ctx), TEST, "first call passes")
  eq(call(fake, ctx), TEST, "second call passes")
  local value, reason = call(fake, ctx)
  eq(value, nil, "third call blocked")
  assert(reason:find("same input 3 times"), "nudge text: " .. tostring(reason))
  value, reason = call(fake, ctx)
  eq(value, nil, "fourth call blocked")
  assert(reason:find("All tools are stopped"), "halt text: " .. tostring(reason))
  eq(#fake.warnings, 2, "warnings logged")
end)

case("plugin skips nested calls", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  ctx.origin = "nested"
  for i = 1, 5 do
    eq(call(fake, ctx), TEST, "nested call " .. i)
  end
end)

case("plugin keeps sessions apart", function()
  local fake = load_plugin()
  call(fake, model_ctx("s1"))
  call(fake, model_ctx("s1"))
  eq(call(fake, model_ctx("s2")), TEST, "other session passes")
end)

case("a user message resets a halted session", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  eq(call(fake, ctx), nil, "halted")
  local msg = { text = "try again" }
  eq(fake.slots["agent.user_message"](passthrough, msg, { session_id = "s1" }), msg)
  eq(call(fake, ctx), TEST, "allowed after reset")
end)

case("a user message for an unknown session passes", function()
  local fake = load_plugin()
  local msg = { text = "hi" }
  eq(fake.slots["agent.user_message"](passthrough, msg, { session_id = "new" }), msg)
end)

case("session end forgets the session", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  fake.autocmds["SessionEnd"]({ data = { session_id = "s1" } })
  eq(call(fake, ctx), TEST, "new guard after session end")
end)

-- halt_scope = "repeats" ----------------------------------------------------

local function repeats_guard()
  return detector.new({ max_nudges = 0, halt_scope = detector.HaltScope.REPEATS })
end

case("repeats halt blocks only the repeated call", function()
  local guard = repeats_guard()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "third")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "fourth")
  eq(guard:on_call("read", { path = "new" }, "read"), Verdict.ALLOW, "new call")
end)

case("repeats halt ends at an edit", function()
  local guard = repeats_guard()
  for _ = 1, 3 do
    guard:on_call("bash", TEST, "execute")
  end
  eq(guard:on_call("edit", { path = "a" }, "edit"), Verdict.ALLOW, "edit")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW, "after edit")
end)

case("repeats halt ends at reset", function()
  local guard = repeats_guard()
  for _ = 1, 3 do
    guard:on_call("bash", TEST, "execute")
  end
  guard:reset()
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("repeats halt ends at forget_results", function()
  local guard = repeats_guard()
  for _ = 1, 3 do
    guard:on_call("bash", TEST, "execute")
  end
  guard:forget_results()
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("forget_results keeps the used nudges and a turn halt", function()
  local guard = detector.new()
  for _ = 1, 4 do
    guard:on_call("bash", TEST, "execute")
  end
  eq(guard.nudges, 1, "nudge used")
  guard:forget_results()
  eq(guard:on_call("read", READ, "read"), Verdict.HALT, "turn halt holds")
end)

case("plugin lifts repeat blocks after a compaction", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats" })
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  eq(call(fake, ctx), nil, "blocked")
  fake.autocmds["CompactionDone"]({ data = { session_id = "s1" } })
  eq(call(fake, ctx), TEST, "allowed after compaction")
end)

case("plugin ignores a compaction of an unknown session", function()
  local fake = load_plugin()
  fake.autocmds["CompactionDone"]({ data = { session_id = "none" } })
end)

case("a saved result is given back by call", function()
  local guard = repeats_guard()
  guard:on_call("bash", TEST, "execute")
  guard:record_result("bash", TEST, "ok 4 passed")
  eq(guard:result_of("bash", TEST), "ok 4 passed")
  eq(guard:result_of("read", READ), nil, "other call")
  eq(guard:result_of("bash", { command = "  cargo test  " }), "ok 4 passed", "canonical key")
end)

case("an edit or compaction drops the saved results", function()
  local guard = repeats_guard()
  guard:on_call("bash", TEST, "execute")
  guard:record_result("bash", TEST, "old")
  guard:on_call("edit", { path = "a" }, "edit")
  eq(guard:result_of("bash", TEST), nil, "after edit")
  guard:on_call("bash", TEST, "execute")
  guard:record_result("bash", TEST, "new")
  guard:forget_results()
  eq(guard:result_of("bash", TEST), nil, "after forget_results")
end)

case("results of calls that left the window are dropped", function()
  local guard = detector.new({ window = 2, halt_scope = detector.HaltScope.REPEATS })
  for i = 1, 5 do
    local input = { path = "f" .. i }
    guard:on_call("read", input, "read")
    guard:record_result("read", input, "text " .. i)
  end
  eq(guard:result_of("read", { path = "f1" }), nil, "old call")
  eq(guard:result_of("read", { path = "f5" }), "text 5", "newest call")
end)

case("a blocked call keeps its result", function()
  local guard = repeats_guard()
  for i = 1, 2 do
    guard:on_call("bash", TEST, "execute")
    guard:record_result("bash", TEST, "result " .. i)
  end
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
  for i = 1, 10 do
    local input = { path = "other" .. i }
    guard:on_call("read", input, "read")
    guard:record_result("read", input, "x")
  end
  eq(guard:result_of("bash", TEST), "result 2")
end)

local function run_and_answer(fake, ctx, text)
  local input = call(fake, ctx)
  if input then
    local out_ctx = { origin = "model", session_id = ctx.session_id, tool = ctx.tool, input = TEST }
    fake.slots["tool.*.output"](passthrough, { text = text, is_error = false }, out_ctx)
  end
  return input
end

case("plugin gives the earlier result back with a repeats block", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats" })
  local ctx = model_ctx("s1")
  run_and_answer(fake, ctx, "first")
  run_and_answer(fake, ctx, "test result: ok. 4 passed")
  local input, reason
  for _ = 1, 3 do
    input, reason = call(fake, ctx)
  end
  eq(input, nil, "blocked")
  assert(reason:find("test result: ok. 4 passed", 1, true), "result in reason: " .. tostring(reason))
end)

case("plugin does not save errors or receipts", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats" })
  local ctx = model_ctx("s1")
  call(fake, ctx)
  local out_ctx = { origin = "model", session_id = "s1", tool = "bash", input = TEST }
  fake.slots["tool.*.output"](passthrough, { text = "boom", is_error = true }, out_ctx)
  local receipt_ctx = { origin = "model", session_id = "s1", tool = "bash", input = TEST, receipt = true }
  fake.slots["tool.*.output"](passthrough, { text = "moved", is_error = false }, receipt_ctx)
  local _, reason
  for _ = 1, 4 do
    _, reason = call(fake, ctx)
  end
  assert(not reason:find("before:", 1, true), "no saved result: " .. reason)
end)

case("plugin output layer passes the value on", function()
  local fake = load_plugin()
  local out = { text = "x", is_error = false }
  local ctx = { origin = "model", session_id = "none", tool = "bash", input = TEST }
  eq(fake.slots["tool.*.output"](passthrough, out, ctx), out)
end)

case("plugin cuts a long saved result", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats" })
  local ctx = model_ctx("s1")
  run_and_answer(fake, ctx, string.rep("a", 20000))
  run_and_answer(fake, ctx, string.rep("a", 20000))
  local _, reason
  for _ = 1, 3 do
    _, reason = call(fake, ctx)
  end
  assert(#reason < 9000, "reason length " .. #reason)
end)

case("an unknown halt_scope is refused", function()
  local ok = pcall(detector.new, { halt_scope = "session" })
  eq(ok, false)
end)

case("property: a repeats halt never blocks a call that was not repeated", function()
  math.randomseed(5)
  local inputs = { { path = "a" }, { path = "b" }, { path = "c" }, { command = "t" } }
  for _ = 1, 500 do
    local guard = repeats_guard()
    local seen = {}
    for _ = 1, 30 do
      local input = inputs[math.random(#inputs)]
      local kind = math.random() < 0.1 and "edit" or "read"
      local key = detector.canonical(input) .. kind
      if kind == "edit" then
        seen = {}
      end
      local verdict = guard:on_call("t", input, kind)
      if not seen[key] then
        eq(verdict, Verdict.ALLOW, "first call since the last edit")
      end
      seen[key] = true
    end
  end
end)

case("plugin setup gives new sessions a repeats halt", function()
  local fake = load_plugin()
  package.loaded["loop_guard"].setup({ halt_scope = "repeats", max_nudges = 0 })
  local ctx = model_ctx("s9")
  call(fake, ctx)
  call(fake, ctx)
  local value, reason = call(fake, ctx)
  eq(value, nil, "third call blocked")
  assert(reason:find("blocked until a file changes"), "halt text: " .. tostring(reason))
  local read_ctx = { origin = "model", session_id = "s9", tool = "read", tool_kind = "read" }
  eq(fake.slots["tool.*.input"](passthrough, READ, read_ctx), READ, "other call passes")
end)

case("plugin setup refuses an unknown halt_scope", function()
  load_plugin()
  local ok = pcall(package.loaded["loop_guard"].setup, { halt_scope = "nope" })
  eq(ok, false)
end)

-- same results -------------------------------------------------------------

local LONG = string.rep("backhand/src/v3/inode.rs:12: pub struct Inode\n", 3)

local function run(guard, tool, input, text)
  local verdict = guard:on_call(tool, input, "read")
  guard:record_result(tool, input, text)
  return verdict
end

case("the default window holds 16 calls", function()
  eq(detector.new().window, 16)
end)

case("a call that gives the same result again is blocked sooner", function()
  local guard = repeats_guard()
  local narrow = { command = "grep -n Inode inode.rs | head -40" }
  local wide = { command = "grep -n Inode inode.rs | head -50" }
  eq(run(guard, "bash", narrow, LONG), Verdict.ALLOW, "first")
  eq(run(guard, "bash", wide, LONG), Verdict.ALLOW, "same result, other input")
  eq(guard:on_call("bash", wide, "read"), Verdict.HALT, "second call of the same input")
end)

case("short equal results do not count", function()
  local guard = repeats_guard()
  run(guard, "grep", { pattern = "a" }, "No matches")
  run(guard, "grep", { pattern = "b" }, "No matches")
  eq(guard:on_call("grep", { pattern = "b" }, "read"), Verdict.ALLOW)
end)

case("equal results of two tools do not count", function()
  local guard = repeats_guard()
  run(guard, "read", READ, LONG)
  run(guard, "bash", TEST, LONG)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW)
end)

case("an edit forgets the recent results", function()
  local guard = repeats_guard()
  run(guard, "bash", { command = "a" }, LONG)
  guard:on_call("edit", { path = "x" }, "edit")
  run(guard, "bash", { command = "b" }, LONG)
  eq(guard:on_call("bash", { command = "b" }, "read"), Verdict.ALLOW)
end)

case("property: the lists stay inside the window", function()
  math.randomseed(11)
  local texts = { LONG, LONG .. "x", "short" }
  for _ = 1, 300 do
    local guard = detector.new({ window = math.random(1, 6), max_repeats = math.random(2, 4),
      halt_scope = detector.HaltScope.REPEATS })
    for _ = 1, 40 do
      local input = { n = math.random(1, 5) }
      if guard:on_call("t", input, "read") == Verdict.ALLOW then
        guard:record_result("t", input, texts[math.random(#texts)])
      end
      assert(#guard.recent <= guard.window, "recent overflow")
      assert(#guard.recent_results <= guard.window, "recent_results overflow")
    end
  end
end)

-- stuck_action ---------------------------------------------------------------

local function stuck_guard()
  return detector.new({ max_nudges = 0, halt_scope = detector.HaltScope.REPEATS,
    stuck_action = detector.StuckAction.ASK })
end

case("the third blocked call in a row asks the user", function()
  local guard = stuck_guard()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 1")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 2")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.STUCK, "block 3")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "count starts again")
end)

case("a new result ends the run of blocks", function()
  local guard = stuck_guard()
  for _ = 1, 4 do
    guard:on_call("bash", TEST, "execute")
  end
  eq(guard.blocks_in_row, 2)
  eq(guard:on_call("read", READ, "read"), Verdict.ALLOW)
  eq(guard.blocks_in_row, 2, "an allowed call alone does not end the run")
  guard:record_result("read", READ, "a new result")
  eq(guard.blocks_in_row, 0)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 1 again")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 2 again")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.STUCK)
end)

case("a turn halt also asks", function()
  local guard = detector.new({ stuck_action = detector.StuckAction.ASK })
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.NUDGE, "nudge")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "turn halt")
  eq(guard:on_call("read", READ, "read"), Verdict.STUCK, "third block in a row")
end)

case("the block action never asks", function()
  local guard = repeats_guard()
  for i = 1, 20 do
    assert(guard:on_call("bash", TEST, "execute") ~= Verdict.STUCK, "call " .. i)
  end
end)

case("a reset ends the run of blocks", function()
  local guard = stuck_guard()
  for _ = 1, 4 do
    guard:on_call("bash", TEST, "execute")
  end
  guard:reset()
  eq(guard.blocks_in_row, 0)
end)

case("an unknown stuck_action is refused", function()
  local ok = pcall(detector.new, { stuck_action = "stop" })
  eq(ok, false)
end)

case("plugin asks the user when the model is stuck", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "ask", max_nudges = 0 })
  local ctx = model_ctx("s1")
  call(fake, ctx)
  call(fake, ctx)
  call(fake, ctx)
  call(fake, ctx)
  local value, answer = call(fake, ctx)
  eq(value, nil, "no rewrite")
  eq(type(answer), "table", "ask table")
  assert(answer.ask:find("3 blocked calls in a row", 1, true), "ask text: " .. tostring(answer.ask))
  eq(fake.warnings[#fake.warnings], "loop_guard: ask on bash")
end)

-- compact and same-result notices ---------------------------------------------

local Notice = detector.Notice

local function compact_guard()
  return detector.new({ max_nudges = 0, halt_scope = detector.HaltScope.REPEATS,
    stuck_action = detector.StuckAction.COMPACT })
end

case("the compact action makes the third block in a row stuck", function()
  local guard = compact_guard()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.STUCK)
  eq(guard:stuck_calls()[1], "bash " .. detector.canonical(TEST), "named call")
end)

case("the third same result gets a notice", function()
  local guard = compact_guard()
  for i = 1, 2 do
    local input = { command = "grep x | head -" .. i }
    guard:on_call("bash", input, "execute")
    eq(guard:record_result("bash", input, LONG), Notice.NONE, "result " .. i)
  end
  local input = { command = "grep x | head -9" }
  guard:on_call("bash", input, "execute")
  eq(guard:record_result("bash", input, LONG), Notice.SAME_RESULT)
end)

case("short results and results of other tools get no notice", function()
  local guard = compact_guard()
  for i = 1, 5 do
    eq(guard:record_result("grep", { pattern = "p" .. i }, "No matches"), Notice.NONE, "short " .. i)
  end
  guard:record_result("read", READ, LONG)
  guard:record_result("bash", TEST, LONG)
  eq(guard:record_result("grep", { pattern = "q" }, LONG), Notice.NONE, "one result per tool")
end)

case("an edit that worked clears the results for notices", function()
  local guard = compact_guard()
  guard:record_result("bash", { command = "a" }, LONG)
  guard:record_result("bash", { command = "b" }, LONG)
  guard:edit_succeeded()
  eq(guard:record_result("bash", { command = "c" }, LONG), Notice.NONE)
end)

case("notices count toward stuck", function()
  local guard = compact_guard()
  local notices = {}
  for i = 1, 5 do
    notices[i] = guard:record_result("bash", { command = "cat f | head -" .. i }, LONG)
  end
  eq(notices[3], Notice.SAME_RESULT, "third")
  eq(notices[4], Notice.SAME_RESULT, "fourth")
  eq(notices[5], Notice.STUCK, "fifth makes 3 in a row")
end)

case("blocks and notices count in one run", function()
  local guard = compact_guard()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  guard:record_result("read", { path = "a", limit = 1 }, LONG)
  guard:record_result("read", { path = "a", limit = 2 }, LONG)
  eq(guard:record_result("read", { path = "a", limit = 3 }, LONG), Notice.SAME_RESULT, "repeat 1")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "repeat 2")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.STUCK, "repeat 3")
end)

case("a new result between them breaks the run", function()
  local guard = compact_guard()
  guard:on_call("bash", TEST, "execute")
  guard:on_call("bash", TEST, "execute")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 1")
  guard:record_result("read", READ, "a new result")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 1 again")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.HALT, "block 2")
  eq(guard:on_call("bash", TEST, "execute"), Verdict.STUCK, "block 3")
end)

case("with ask, a stuck notice asks at the next call", function()
  local guard = detector.new({ stuck_action = detector.StuckAction.ASK })
  for i = 1, 5 do
    guard:record_result("bash", { command = "x" .. i }, LONG)
  end
  eq(guard:on_call("read", { path = "new" }, "read"), Verdict.STUCK, "asks")
  eq(guard:on_call("read", { path = "new" }, "read"), Verdict.ALLOW, "only once")
end)

case("an error result ends the run", function()
  local guard = compact_guard()
  for _ = 1, 4 do
    guard:on_call("bash", TEST, "execute")
  end
  guard:note_new_result()
  eq(guard.blocks_in_row, 0)
end)

case("after_compaction forgets the run and lifts the blocks", function()
  local guard = compact_guard()
  for _ = 1, 4 do
    guard:on_call("bash", TEST, "execute")
  end
  guard:record_result("read", READ, LONG)
  guard:after_compaction()
  eq(guard.blocks_in_row, 0)
  eq(#guard:stuck_calls(), 0)
  eq(guard:on_call("bash", TEST, "execute"), Verdict.ALLOW, "block lifted")
end)

case("property: the run and the lists stay bounded", function()
  math.randomseed(17)
  local texts = { LONG, LONG .. "y", "short" }
  local actions = { detector.StuckAction.BLOCK, detector.StuckAction.ASK, detector.StuckAction.COMPACT }
  for _ = 1, 300 do
    local guard = detector.new({ halt_scope = detector.HaltScope.REPEATS,
      stuck_action = actions[math.random(#actions)], max_blocks_in_row = math.random(1, 4) })
    for _ = 1, 80 do
      local input = { n = math.random(1, 6) }
      local verdict = guard:on_call("t", input, math.random() < 0.05 and "edit" or "read")
      if verdict == Verdict.STUCK then
        assert(guard.stuck_action ~= detector.StuckAction.BLOCK, "block never gets stuck")
      end
      if verdict == Verdict.ALLOW and math.random() < 0.9 then
        local notice = guard:record_result("t", input, texts[math.random(#texts)])
        if notice == Notice.STUCK then
          assert(guard.stuck_action ~= detector.StuckAction.BLOCK, "block never gets a stuck notice")
        end
      end
      assert(guard.blocks_in_row < guard.max_blocks_in_row, "run not reset")
      assert(#guard:stuck_calls() <= 5, "too many stuck calls")
      assert(#guard.results_since_edit <= 64, "too many results")
    end
  end
end)

case("plugin compacts when the model is stuck in auto mode", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  local value, reason = call(fake, ctx)
  eq(value, nil, "blocked")
  assert(reason:find("blocked until a file changes", 1, true), "block text: " .. tostring(reason))
  eq(#fake.compactions, 1, "one compaction")
  eq(fake.compactions[1].session, "s1")
  assert(fake.compactions[1].instructions:find("cargo test", 1, true), "names the call")
  eq(fake.warnings[#fake.warnings], "loop_guard: compact on bash")
end)

case("plugin still blocks when maki cannot compact", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  fake.compact_error = "a compaction is already queued"
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  eq(call(fake, ctx), nil, "blocked")
  eq(#fake.compactions, 0)
  assert(fake.warnings[#fake.warnings]:find("cannot compact", 1, true), "warning")
end)

local function answer(fake, session, tool, input, text, extra)
  local out_ctx = { origin = "model", session_id = session, tool = tool, input = input, tool_kind = "read" }
  for k, v in pairs(extra or {}) do
    out_ctx[k] = v
  end
  return fake.slots["tool.*.output"](passthrough, { text = text, is_error = false }, out_ctx)
end

case("plugin adds a notice to a repeated result", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for i = 1, 3 do
    local input = { command = "grep | head -" .. i }
    fake.slots["tool.*.input"](passthrough, input, ctx)
    local out = answer(fake, "s1", "bash", input, LONG)
    if i < 3 then
      eq(out.text, LONG, "no notice " .. i)
    else
      assert(out.text:find("gave this same result 2 times", 1, true), "notice: " .. out.text)
    end
  end
end)

case("plugin compacts on a stuck notice", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact" })
  local ctx = model_ctx("s1")
  for i = 1, 5 do
    local input = { command = "grep | head -" .. i }
    fake.slots["tool.*.input"](passthrough, input, ctx)
    answer(fake, "s1", "bash", input, LONG)
  end
  eq(#fake.compactions, 1)
end)

case("plugin clears the notices after an edit that worked", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for i = 1, 2 do
    local input = { command = "t" .. i }
    fake.slots["tool.*.input"](passthrough, input, ctx)
    answer(fake, "s1", "bash", input, LONG)
  end
  answer(fake, "s1", "edit", { path = "a" }, "ok", { tool_kind = "edit" })
  local input = { command = "t3" }
  fake.slots["tool.*.input"](passthrough, input, ctx)
  eq(answer(fake, "s1", "bash", input, LONG).text, LONG, "no notice after the edit")
end)

case("plugin compaction event forgets the run", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  local ctx = model_ctx("s1")
  for _ = 1, 4 do
    call(fake, ctx)
  end
  fake.autocmds["CompactionDone"]({ data = { session_id = "s1" } })
  eq(call(fake, ctx), TEST, "allowed after the compaction")
end)

-- subagents ---------------------------------------------------------------------

local function sub_turn(fake, session, task, ids)
  local content = {}
  for _, id in ipairs(ids) do
    content[#content + 1] = { type = "tool_use", id = id, name = "bash", input = TEST }
  end
  fake.autocmds["TurnComplete"]({ data = { session_id = session, id = task, message = { content = content } } })
end

local function sub_call(fake, session, id)
  local ctx = { origin = "model", session_id = session, tool = "bash", tool_kind = "execute", tool_id = id }
  return fake.slots["tool.*.input"](passthrough, TEST, ctx)
end

case("calls of a subagent do not count as repeats of the parent", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact" })
  local ctx = model_ctx("s1")
  call(fake, ctx)
  call(fake, ctx)
  sub_turn(fake, "s1", "t1", { "c1" })
  eq(sub_call(fake, "s1", "c1"), TEST, "first call of the subagent passes")
end)

case("a stuck subagent gets its own compaction", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  local ids = { "c1", "c2", "c3", "c4", "c5" }
  sub_turn(fake, "s1", "t1", ids)
  for i = 1, 5 do
    sub_call(fake, "s1", ids[i])
  end
  eq(#fake.compactions, 1, "one compaction")
  eq(fake.compactions[1].session, "s1")
  eq(fake.compactions[1].task, "t1", "the subagent")
  eq(fake.warnings[#fake.warnings], "loop_guard: compact on bash in a subagent")
end)

case("a subagent compaction lifts its blocks at once", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  local ids = { "c1", "c2", "c3", "c4", "c5", "c6" }
  sub_turn(fake, "s1", "t1", ids)
  for i = 1, 5 do
    sub_call(fake, "s1", ids[i])
  end
  eq(sub_call(fake, "s1", "c6"), TEST, "allowed after the compaction")
end)

case("the main session compaction has no task", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", stuck_action = "compact", max_nudges = 0 })
  local ctx = model_ctx("s1")
  for _ = 1, 5 do
    call(fake, ctx)
  end
  eq(#fake.compactions, 1)
  eq(fake.compactions[1].task, nil)
end)

case("a TurnComplete of the main agent changes nothing", function()
  local fake = load_plugin()
  fake.autocmds["TurnComplete"]({ data = { session_id = "s1", message = { content = {
    { type = "tool_use", id = "c1", name = "bash", input = TEST } } } } })
  fake.autocmds["TurnComplete"]({ data = { session_id = "s1", id = "t1" } })
  fake.autocmds["TurnComplete"]({ data = { session_id = "s1", id = "t1", message = { content = "text" } } })
  local ctx = model_ctx("s1")
  call(fake, ctx)
  call(fake, ctx)
  local ctx2 = { origin = "model", session_id = "s1", tool = "bash", tool_kind = "execute", tool_id = "c1" }
  local value = fake.slots["tool.*.input"](passthrough, TEST, ctx2)
  eq(value, nil, "c1 is a call of the main agent, and its third repeat")
end)

case("a user message does not reset the guard of a subagent", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", max_nudges = 0 })
  sub_turn(fake, "s1", "t1", { "c1", "c2", "c3" })
  sub_call(fake, "s1", "c1")
  sub_call(fake, "s1", "c2")
  fake.slots["agent.user_message"](passthrough, { text = "hi" }, { session_id = "s1" })
  eq(sub_call(fake, "s1", "c3"), nil, "still the third repeat")
end)

case("a blocked subagent call is forgotten", function()
  local fake = load_plugin()
  require("loop_guard").setup({ halt_scope = "repeats", max_nudges = 0 })
  sub_turn(fake, "s1", "t1", { "c1", "c2", "c3" })
  sub_call(fake, "s1", "c1")
  sub_call(fake, "s1", "c2")
  eq(sub_call(fake, "s1", "c3"), nil, "blocked")
  -- c3 is no longer a call of t1, so it counts for the main agent.
  local ctx = { origin = "model", session_id = "s1", tool = "bash", tool_kind = "execute", tool_id = "c3" }
  eq(fake.slots["tool.*.input"](passthrough, TEST, ctx), TEST, "first call of the main agent")
end)

case("plugin clears the notices after an edit whose result is a diff", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for i = 1, 2 do
    local input = { command = "d" .. i }
    fake.slots["tool.*.input"](passthrough, input, ctx)
    answer(fake, "s1", "bash", input, LONG)
  end
  local edit_ctx = { origin = "model", session_id = "s1", tool = "edit", input = { path = "a" }, tool_kind = "edit" }
  fake.slots["tool.*.output"](passthrough, { diff = { path = "a" }, is_error = false }, edit_ctx)
  local input = { command = "d3" }
  fake.slots["tool.*.input"](passthrough, input, ctx)
  eq(answer(fake, "s1", "bash", input, LONG).text, LONG, "no notice after the edit")
end)

case("plugin keeps the notices after an edit that failed", function()
  local fake = load_plugin()
  local ctx = model_ctx("s1")
  for i = 1, 2 do
    local input = { command = "f" .. i }
    fake.slots["tool.*.input"](passthrough, input, ctx)
    answer(fake, "s1", "bash", input, LONG)
  end
  local edit_ctx = { origin = "model", session_id = "s1", tool = "edit", input = { path = "a" }, tool_kind = "edit" }
  fake.slots["tool.*.output"](passthrough, { text = "old_string not found", is_error = true }, edit_ctx)
  local input = { command = "f3" }
  fake.slots["tool.*.input"](passthrough, input, ctx)
  local out = answer(fake, "s1", "bash", input, LONG)
  assert(out.text:find("gave this same result", 1, true), "notice after a failed edit")
end)

th.finish()
