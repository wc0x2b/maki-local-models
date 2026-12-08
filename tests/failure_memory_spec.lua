-- Tests for failure_memory. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local select = require("failure_memory.select")

local case = th.case
local eq = th.eq

local function result(index, text, bytes)
  return { index = index, tool = "bash", text = text, bytes = bytes or #text }
end

local function same_list(actual, expected, what)
  eq(#actual, #expected, (what or "list") .. " length")
  for i = 1, #expected do
    eq(actual[i], expected[i], (what or "list") .. "[" .. i .. "]")
  end
end

-- looks_failed -----------------------------------------------------------

case("failure texts are found", function()
  local texts = {
    "error[E0308]: mismatched types",
    "Error: file missing",
    "test result: FAILED. 1 passed; 2 failed",
    "thread 'main' panicked at src/main.rs:3",
    "Traceback (most recent call last):",
    "AssertionError: 1 != 2",
    "some output\nExit code: 1",
    "Exit code: 101",
    "old_string not found in file",
    "2 failed, 3 passed",
    "error: failed to compile",
  }
  for _, text in ipairs(texts) do
    assert(select.looks_failed(text), "missed: " .. text)
  end
end)

case("normal texts are not failures", function()
  local texts = {
    "test result: ok. 3 passed; 0 failed",
    "Exit code: 0",
    "wrote 6 bytes to note.txt",
    "fn handle_error(e: Error) {}",
    "",
  }
  table.insert(texts, "=== 10 passed, 0 failed in 0.5s ===")
  for _, text in ipairs(texts) do
    eq(select.looks_failed(text), false, text)
  end
end)

case("non-string texts are not failures", function()
  eq(select.looks_failed(nil), false, "nil")
  eq(select.looks_failed(12), false, "number")
end)

-- is_failure -------------------------------------------------------------

case("is_error marks a failure that the text does not show", function()
  eq(select.is_failure({ text = "permission denied", is_error = true }), true, "is_error")
end)

case("the text marks a failure when is_error is false or missing", function()
  eq(select.is_failure({ text = "Exit code: 1", is_error = false }), true, "false")
  eq(select.is_failure({ text = "Exit code: 1" }), true, "missing")
end)

case("a success with no is_error is not a failure", function()
  eq(select.is_failure({ text = "ok", is_error = false }), false, "false")
  eq(select.is_failure({ text = "ok" }), false, "missing")
end)

-- keep_failures ----------------------------------------------------------

case("successes stay collapsed", function()
  local results = { result(1, "ok"), result(2, "done"), result(3, "fine") }
  same_list(select.keep_failures(results, { 1, 2 }), { 1, 2 })
end)

case("failures leave the collapse list", function()
  local results = { result(1, "ok"), result(2, "Exit code: 1"), result(3, "ok") }
  same_list(select.keep_failures(results, { 1, 2 }), { 1 })
end)

case("the newest failures win when the count is full", function()
  local results = {}
  for i = 1, 6 do
    results[i] = result(i, "Exit code: 1")
  end
  local remaining = select.keep_failures(results, { 1, 2, 3, 4, 5, 6 }, { max_kept = 2 })
  same_list(remaining, { 1, 2, 3, 4 })
end)

case("a result with is_error leaves the collapse list", function()
  local results = { result(1, "ok"), result(2, "permission denied") }
  results[2].is_error = true
  same_list(select.keep_failures(results, { 1, 2 }), { 1 })
end)

case("a large failure stays collapsed", function()
  local results = { result(1, "Exit code: 1", 50000), result(2, "Exit code: 1", 100) }
  same_list(select.keep_failures(results, { 1, 2 }), { 1 })
end)

case("the total byte limit holds", function()
  local results = { result(1, "Exit code: 1", 6000), result(2, "Exit code: 1", 6000), result(3, "Exit code: 1", 6000) }
  local remaining = select.keep_failures(results, { 1, 2, 3 }, { max_total_bytes = 12000 })
  same_list(remaining, { 1 })
end)

case("results that are not collapsed are not touched", function()
  local results = { result(1, "Exit code: 1"), result(2, "Exit code: 1") }
  same_list(select.keep_failures(results, {}), {})
end)

case("an index with no result stays collapsed", function()
  local results = { result(1, "Exit code: 1") }
  same_list(select.keep_failures(results, { 1, 7 }), { 7 })
end)

case("a result with no bytes field stays collapsed", function()
  local results = { { index = 1, text = "Exit code: 1" } }
  same_list(select.keep_failures(results, { 1 }), { 1 })
end)

case("the order of the collapse list is kept", function()
  local results = { result(1, "ok"), result(2, "Exit code: 1"), result(3, "ok") }
  same_list(select.keep_failures(results, { 3, 2, 1 }), { 3, 1 })
end)

case("property: limits hold and only failures are kept", function()
  math.randomseed(11)
  local texts = { "ok", "done", "Exit code: 1", "error: bad", "panicked" }
  for _ = 1, 2000 do
    local results = {}
    local collapse = {}
    local count = math.random(0, 20)
    for i = 1, count do
      results[i] = result(i, texts[math.random(#texts)], math.random(1, 12000))
      results[i].is_error = math.random() < 0.2
      if math.random() < 0.7 then
        collapse[#collapse + 1] = i
      end
    end
    local opts = { max_kept = math.random(0, 5), max_total_bytes = math.random(0, 30000) }
    local remaining = select.keep_failures(results, collapse, opts)

    local still = {}
    for _, index in ipairs(remaining) do
      still[index] = true
    end
    local kept_count, kept_bytes = 0, 0
    for _, index in ipairs(collapse) do
      if not still[index] then
        local r = results[index]
        assert(select.is_failure(r), "kept a success")
        assert(r.bytes <= select.DEFAULTS.max_result_bytes, "kept a large result")
        kept_count = kept_count + 1
        kept_bytes = kept_bytes + r.bytes
      end
    end
    assert(kept_count <= opts.max_kept, "too many kept")
    assert(kept_bytes <= opts.max_total_bytes, "too many bytes kept")
    assert(#remaining + kept_count == #collapse, "lost an index")
  end
end)

-- plugin -----------------------------------------------------------------

case("plugin removes failures from the collapse list", function()
  local fake = th.load_plugin("failure_memory")
  local prep = {
    results = { result(1, "ok"), result(2, "error: boom") },
    collapse = { 1, 2 },
    budget = 100,
  }
  local value = fake.slots["agent.compact.prepare"](th.passthrough, prep, { session_id = "s1" })
  same_list(value.collapse, { 1 })
  same_list(fake.infos, { "failure_memory: kept 1 of 2 collapsed results" }, "log")
end)

th.finish()
