-- Tests for session_notes. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local store_module = require("session_notes.store")

local case = th.case
local eq = th.eq

local MAIN = store_module.owner("s1", nil)
local SUB = store_module.owner("s1", "t1")
local OTHER_SESSION = store_module.owner("s2", nil)
local NOTES = "SuperBlock: 0x40 bytes, s_major at 0x1c"
local AUTO = store_module.REASON_AUTO
local OVERFLOW = "overflow"

-- store ----------------------------------------------------------------

case("owner keys the main agent and each subagent apart", function()
  eq(MAIN, "s1/main")
  eq(SUB, "s1/t1")
end)

case("write replaces the notes", function()
  local s = store_module.new()
  s:write(MAIN, "old")
  local text, is_error = s:write(MAIN, NOTES)
  eq(is_error, false, "is_error")
  assert(text:find(tostring(#NOTES)), "text names the size: " .. text)
  eq(s:read(MAIN), NOTES)
end)

case("notes longer than the limit are cut and saved", function()
  local s = store_module.new({ max_bytes = 8 })
  s:write(MAIN, "short")
  local text, is_error = s:write(MAIN, string.rep("x", 9))
  eq(is_error, false, "is_error")
  assert(text:find("9 bytes", 1, true) and text:find("first 8 bytes", 1, true), "text: " .. text)
  eq(s:read(MAIN), string.rep("x", 8))
end)

case("notes at the limit are saved whole", function()
  local s = store_module.new({ max_bytes = 8 })
  local text = s:write(MAIN, string.rep("x", 8))
  eq(s:read(MAIN), string.rep("x", 8))
  assert(text:find("Saved 8 bytes", 1, true), text)
end)

case("cut ends at a line end in the second half", function()
  eq(store_module.cut("aaaa\nbbbb\ncccc", 12), "aaaa\nbbbb")
  -- A line end in the first half would lose too much, so cut at the limit.
  eq(store_module.cut("a\nbbbbbbbbbbbb", 10), "a\nbbbbbbbb")
  eq(store_module.cut("short", 10), "short")
  eq(store_module.cut("", 10), "")
end)

case("cut does not split a UTF-8 character", function()
  -- "\226\134\146" is the 3-byte arrow U+2192.
  local text = "abcd\226\134\146ef"
  eq(store_module.cut(text, 5), "abcd")
  eq(store_module.cut(text, 6), "abcd")
  eq(store_module.cut(text, 7), "abcd\226\134\146")
end)

case("property: cut is a prefix within the limit", function()
  math.randomseed(11)
  local parts = { "a", "b", "\n", "\226\134\146", "\195\169" }
  for _ = 1, 300 do
    local pieces = {}
    for i = 1, math.random(0, 40) do
      pieces[i] = parts[math.random(#parts)]
    end
    local text = table.concat(pieces)
    local max_bytes = math.random(1, 50)
    local cut = store_module.cut(text, max_bytes)
    assert(#cut <= max_bytes, "within the limit")
    eq(text:sub(1, #cut), cut, "prefix")
    if #text <= max_bytes then
      eq(cut, text, "short text is whole")
    end
    local next_byte = text:byte(#cut + 1)
    assert(not next_byte or next_byte < 0x80 or next_byte > 0xBF, "no split character")
  end
end)

case("a bad max_bytes is refused", function()
  assert(not pcall(store_module.new, { max_bytes = 0 }), "zero")
  assert(not pcall(store_module.new, { max_bytes = "big" }), "string")
end)

case("agents have their own notes", function()
  local s = store_module.new()
  s:write(MAIN, "main notes")
  s:write(SUB, "sub notes")
  eq(s:read(MAIN), "main notes")
  eq(s:read(SUB), "sub notes")
  eq(s:read(OTHER_SESSION), "")
end)

case("the first automatic compaction asks the agent to save", function()
  local s = store_module.new()
  local result = s:before_compaction(MAIN, AUTO)
  eq(result.defer, s:save_text(), "defer")
  eq(result.continue, nil, "no notes to put back")
end)

local WINDOW = 32768
local FULL = 27000
local AFTER_SUMMARY = 3000

case("the compaction after the save turn puts the notes back", function()
  local s = store_module.new()
  s:before_compaction(MAIN, AUTO)
  s:write(MAIN, NOTES)
  s:on_turn(MAIN, FULL, WINDOW)
  local result = s:before_compaction(MAIN, AUTO)
  eq(result.defer, nil, "no second defer")
  eq(result.continue, string.format(store_module.RESUME_TEXT, NOTES), "continue")
end)

case("an agent that does not save still compacts after one defer", function()
  local s = store_module.new()
  s:before_compaction(MAIN, AUTO)
  eq(s:before_compaction(MAIN, AUTO), nil, "no defer and no notes")
end)

case("each fill of the window gets its own save turn", function()
  local s = store_module.new()
  s:before_compaction(MAIN, AUTO)
  s:write(MAIN, NOTES)
  s:before_compaction(MAIN, AUTO)
  s:on_turn(MAIN, AFTER_SUMMARY, WINDOW)
  local result = s:before_compaction(MAIN, AUTO)
  eq(result.defer, s:save_text(), "defer again")
end)

case("a refused defer still gives the next fill a save turn", function()
  local s = store_module.new()
  s:before_compaction(MAIN, AUTO)
  -- maki refused the defer and compacted at once.
  s:on_turn(MAIN, AFTER_SUMMARY, WINDOW)
  eq(s:before_compaction(MAIN, AUTO).defer, s:save_text(), "defer")
end)

case("a defer keeps the notes in case maki compacts at once", function()
  local s = store_module.new()
  s:write(MAIN, NOTES)
  local result = s:before_compaction(MAIN, AUTO)
  eq(result.defer, s:save_text(), "defer")
  eq(result.continue, string.format(store_module.RESUME_TEXT, NOTES), "continue")
end)

case("missing or bad sizes do not start a new fill", function()
  local s = store_module.new()
  s:before_compaction(MAIN, AUTO)
  s:on_turn(MAIN, nil, WINDOW)
  s:on_turn(MAIN, AFTER_SUMMARY, nil)
  s:on_turn(MAIN, AFTER_SUMMARY, 0)
  eq(s:before_compaction(MAIN, AUTO), nil, "no second defer")
end)

case("other compaction reasons do not defer", function()
  local s = store_module.new()
  s:write(MAIN, NOTES)
  s:before_compaction(MAIN, AUTO)
  local result = s:before_compaction(MAIN, OVERFLOW)
  eq(result.defer, nil, "no defer on overflow")
  assert(result.continue, "notes still put back")
end)

case("a session end drops only the agents of that session", function()
  local s = store_module.new()
  s:write(MAIN, "a")
  s:write(SUB, "b")
  s:write(OTHER_SESSION, "c")
  s:end_session("s1")
  eq(s:read(MAIN), "")
  eq(s:read(SUB), "")
  eq(s:read(OTHER_SESSION), "c")
end)

-- plugin ---------------------------------------------------------------

local function tool_ctx(session_id, task_id)
  return {
    session_id = function()
      return session_id
    end,
    task_id = function()
      return task_id
    end,
  }
end

case("the save text gives the size limit", function()
  local text = store_module.new():save_text()
  assert(text:find("at most 16384 bytes, about 204 short lines", 1, true), text)
  local small = store_module.new({ max_bytes = 800 }):save_text()
  assert(small:find("at most 800 bytes, about 10 short lines", 1, true), small)
  assert(not small:find("%", 1, true), "no format left in: " .. small)
end)

case("size_hint rounds the lines down", function()
  eq(store_module.size_hint(4096), "at most 4096 bytes, about 51 short lines")
  eq(store_module.size_hint(79), "at most 79 bytes, about 0 short lines")
end)

case("the notes tool description gives the size limit", function()
  local fake = th.load_plugin("session_notes")
  local description = fake.tools.notes.description
  assert(description:find("at most 16384 bytes", 1, true), description)
  assert(description:find("do not copy code", 1, true), description)
end)

case("the slot defers with the save text of the store", function()
  local fake = th.load_plugin("session_notes")
  local value = fake.slots["agent.compact.before"](th.passthrough, { reason = AUTO }, { session_id = "s9" })
  assert(value.defer:find("at most 16384 bytes", 1, true), value.defer)
end)

case("the notes tool writes and the slot puts the notes back", function()
  local fake = th.load_plugin("session_notes")
  local notes_tool = fake.tools.notes
  local out = notes_tool.handler({ text = NOTES }, tool_ctx("s1", "main"))
  eq(out.is_error, false, "is_error")

  local slot = fake.slots["agent.compact.before"]
  local slot_ctx = { session_id = "s1" }
  local deferred = slot(th.passthrough, { reason = AUTO }, slot_ctx)
  assert(deferred.defer, "first compaction defers")
  local value = slot(th.passthrough, { reason = AUTO, continue = "other plugin" }, slot_ctx)
  eq(value.continue, "other plugin\n" .. string.format(store_module.RESUME_TEXT, NOTES),
    "appended after the text of another plugin")
end)

case("a subagent's notes do not go to the main agent", function()
  local fake = th.load_plugin("session_notes")
  fake.tools.notes.handler({ text = NOTES }, tool_ctx("s1", "t1"))
  local slot = fake.slots["agent.compact.before"]
  local main_ctx = { session_id = "s1" }
  slot(th.passthrough, { reason = AUTO }, main_ctx)
  local value = slot(th.passthrough, { reason = AUTO }, main_ctx)
  eq(value.continue, nil, "main agent has no notes")
end)

case("a subagent turn with a small context starts its new fill", function()
  local fake = th.load_plugin("session_notes")
  local slot = fake.slots["agent.compact.before"]
  local sub_ctx = { session_id = "s1", task_id = "t1" }
  slot(th.passthrough, { reason = AUTO }, sub_ctx)
  fake.autocmds.TurnComplete({ data = { session_id = "s1", id = "t1",
    context_size = AFTER_SUMMARY, context_window = WINDOW } })
  assert(slot(th.passthrough, { reason = AUTO }, sub_ctx).defer, "subagent defers again")
end)

case("the session end autocmd drops the notes", function()
  local fake = th.load_plugin("session_notes")
  fake.tools.notes.handler({ text = NOTES }, tool_ctx("s1", "main"))
  fake.autocmds.SessionEnd({ data = { session_id = "s1" } })
  local slot = fake.slots["agent.compact.before"]
  local ctx = { session_id = "s1" }
  slot(th.passthrough, { reason = AUTO }, ctx)
  eq(slot(th.passthrough, { reason = AUTO }, ctx).continue, nil, "no notes")
end)

th.finish()
