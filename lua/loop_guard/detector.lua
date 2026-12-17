-- Finds tool calls that the model repeats without progress.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

M.Verdict = {
  ALLOW = "allow",
  NUDGE = "nudge",
  HALT = "halt",
  -- The model ignored the blocks. The plugin uses stuck_action.
  STUCK = "stuck",
}

-- What record_result found.
M.Notice = {
  NONE = "none",
  -- The tool gave this result max_repeats - 1 times before, since the last
  -- edit that worked.
  SAME_RESULT = "same_result",
  -- The same, and it made max_blocks_in_row in a row. With COMPACT, the
  -- plugin compacts now. With ASK, the next call asks.
  STUCK = "stuck",
}

-- What a halt blocks.
M.HaltScope = {
  -- Every call until the user sends a message. The model must report.
  TURN = "turn",
  -- Only the calls that the model repeated, until a file changes. With no
  -- user to answer, as in `maki -p`, the model can still go on.
  REPEATS = "repeats",
}

-- What to do when the model makes blocked calls again and again.
M.StuckAction = {
  -- Block the calls, as before.
  BLOCK = "block",
  -- Ask the user to allow the call. This stops the run until the user
  -- answers. In `maki -p`, even with `--yolo`, maki refuses the call.
  ASK = "ask",
  -- Compact the session, with a summary that names the repeated calls. In
  -- replays of 56 stuck points of bench runs, Inkling 2 Mini was still
  -- stuck 5 calls later in 49% of the trials with a block, and in 0% with
  -- a compaction.
  COMPACT = "compact",
}

M.DEFAULTS = {
  -- How many recent calls and results to remember. In replays of 274 bench
  -- and user sessions, 16 found 161 more repeated calls than 8, and it
  -- blocked no more calls whose result was new.
  window = 16,
  -- The call that makes this many identical calls in the window is blocked.
  max_repeats = 3,
  -- How many nudges the model gets before all tools stop for the turn.
  max_nudges = 1,
  halt_scope = M.HaltScope.TURN,
  -- How many blocked calls in a row make the guard use stuck_action. In the
  -- same replays, 78% of the repeated calls came after a block, in runs of
  -- up to 222 blocked calls. The model did not change its approach.
  max_blocks_in_row = 3,
  stuck_action = M.StuckAction.BLOCK,
}

-- Short results, such as "ok" or "No matches", come from many different
-- calls. Only longer results that are equal show that two calls are the same.
local MIN_SAME_RESULT_CHARS = 40

-- How many results since the last edit the same-result notice compares.
local SAME_RESULT_MEMORY = 64

-- How many repeated calls a compaction names.
local MAX_STUCK_CALLS = 5

local EDIT_KIND = "edit"

-- Small models often edit files with sed or a Python script in bash, not
-- with the edit tool. Without these, the guard did not see such an edit,
-- and it blocked the `cargo check` after it as a repeat. A false match only
-- clears the window early, so these are broad.
local SHELL_WRITES = {
  "%f[%w]sed%s[^|;&]*%-i",
  "%f[%w]sed%s[^|;&]*%-%-in%-place",
  "%f[%w]perl%s[^|;&]*%-[a-zA-Z]*i",
  "%f[%w]tee%s",
  "%f[%w]patch%s",
  "%f[%w]mv%s",
  "%f[%w]cp%s",
  "%f[%w]rm%s",
  "%f[%w]touch%s",
  "%f[%w]mkdir%s",
  "%f[%w]git%s+apply",
  "%f[%w]git%s+checkout",
  "%f[%w]git%s+restore",
  "%f[%w]git%s+stash",
  "%f[%w]cargo%s+fmt",
  "write_text%(",
  "%.write%(",
  "open%([^)]*['\"][wax]",
}

-- A redirect such as `> file` or `>> file`. Redirects to a stream, `2>&1`,
-- or to /dev/null, and comparisons such as `n > 3`, write no file.
local function redirects_to_file(command)
  for at, target in command:gmatch("()>+%s*([^%s;|&)]+)") do
    local before = command:sub(at - 1, at - 1)
    local is_operator = before == "-" or before == "=" or before == "<"
    local is_number = target:match("^%d+$") ~= nil
    if not is_operator and not is_number and target ~= "/dev/null"
      and target:sub(1, 1) ~= "=" then
      return true
    end
  end
  return false
end

--- True if the call is a shell command that can change files.
function M.writes_files(tool, input)
  if tool ~= "bash" or type(input) ~= "table" or type(input.command) ~= "string" then
    return false
  end
  local command = input.command
  for _, pattern in ipairs(SHELL_WRITES) do
    if command:find(pattern) then
      return true
    end
  end
  return redirects_to_file(command)
end

local function sorted_keys(tbl)
  local keys = {}
  for key in pairs(tbl) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return keys
end

--- Serializes a value so that equal tables give equal strings, whatever
--- order their keys were inserted in. Like maki's own loop check, it
--- ignores spaces at the start and end of strings.
function M.canonical(value)
  local kind = type(value)
  if kind == "string" then
    return string.format("%q", value:match("^%s*(.-)%s*$"))
  end
  if kind ~= "table" then
    return tostring(value)
  end
  local parts = {}
  for _, key in ipairs(sorted_keys(value)) do
    parts[#parts + 1] = M.canonical(key) .. "=" .. M.canonical(value[key])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local Guard = {}
Guard.__index = Guard

function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Guard)
  self.window = opts.window or M.DEFAULTS.window
  self.max_repeats = opts.max_repeats or M.DEFAULTS.max_repeats
  self.max_nudges = opts.max_nudges or M.DEFAULTS.max_nudges
  self.halt_scope = opts.halt_scope or M.DEFAULTS.halt_scope
  self.max_blocks_in_row = opts.max_blocks_in_row or M.DEFAULTS.max_blocks_in_row
  self.stuck_action = opts.stuck_action or M.DEFAULTS.stuck_action
  assert(self.halt_scope == M.HaltScope.TURN or self.halt_scope == M.HaltScope.REPEATS,
    "unknown halt_scope: " .. tostring(self.halt_scope))
  assert(self.stuck_action == M.StuckAction.BLOCK or self.stuck_action == M.StuckAction.ASK
    or self.stuck_action == M.StuckAction.COMPACT,
    "unknown stuck_action: " .. tostring(self.stuck_action))
  self:reset()
  return self
end

--- Forgets the recent calls and lifts the blocks, but keeps the nudges
--- used and a TURN halt. Use this when the results of earlier calls are
--- out of date or gone: after an edit, or after a compaction took them
--- from the context.
function Guard:forget_results()
  self.recent = {}
  self.blocked = {}
  self.results = {}
  -- The recent results, as "tool\0text", oldest first.
  self.recent_results = {}
end

--- Forgets all calls. Use this when the user sends a new message.
function Guard:reset()
  self.recent = {}
  self.nudges = 0
  self.halted = false
  -- Keys of the calls that a REPEATS halt blocks.
  self.blocked = {}
  -- The last result of each call that can still be blocked.
  self.results = {}
  self.recent_results = {}
  self:forget_stuck()
end

-- Forgets the run of blocks and the results since the last edit.
function Guard:forget_stuck()
  -- Blocked calls and repeated results since the last new result.
  self.blocks_in_row = 0
  -- With ASK, a repeated result asks at the next call.
  self.stuck_pending = false
  -- The repeated calls, newest last, for the compaction summary.
  self.repeated_calls = {}
  -- The results since the last edit that worked, as "tool\0text".
  self.results_since_edit = {}
end

--- Use this after a compaction. The model then has a summary in place of
--- the earlier results, and it must call again to see them.
function Guard:after_compaction()
  self:forget_results()
  self:forget_stuck()
end

local function call_key(tool, input)
  return tool .. "\0" .. M.canonical(input)
end

local function count(list, item)
  local found = 0
  for _, entry in ipairs(list) do
    if entry == item then
      found = found + 1
    end
  end
  return found
end

local function push_bounded(list, item, limit)
  list[#list + 1] = item
  if #list > limit then
    table.remove(list, 1)
  end
end

local function describe(tool, input)
  return (tool .. " " .. M.canonical(input)):sub(1, 300)
end

-- Counts a blocked call or a repeated result. True if that makes the model
-- stuck, and stuck_action is not BLOCK.
function Guard:count_repeat(tool, input)
  local text = describe(tool, input)
  if count(self.repeated_calls, text) == 0 then
    push_bounded(self.repeated_calls, text, MAX_STUCK_CALLS)
  end
  self.blocks_in_row = self.blocks_in_row + 1
  if self.blocks_in_row < self.max_blocks_in_row then
    return false
  end
  self.blocks_in_row = 0
  return self.stuck_action ~= M.StuckAction.BLOCK
end

--- The calls that the model repeated, newest last.
function Guard:stuck_calls()
  return self.repeated_calls
end

--- Use this for a result that record_result does not get, such as an
--- error. A different result shows that the model changed its approach.
function Guard:note_new_result()
  self.blocks_in_row = 0
end

--- Use this when an edit worked. Then a repeated result can tell the
--- model that its change did not help, and it is not a repeat.
function Guard:edit_succeeded()
  self.results_since_edit = {}
end

-- Small models often ask for the same data with a small change, such as
-- `| head -50` in place of `| head -40`. If a tool gives the same result
-- again, the guard counts the call as a repeat, so that the next identical
-- call is blocked sooner.
function Guard:note_same_result(tool, key, text)
  if #text < MIN_SAME_RESULT_CHARS then
    return
  end
  local result_key = tool .. "\0" .. text
  local seen = count(self.recent_results, result_key)
  push_bounded(self.recent_results, result_key, self.window)
  if seen + 1 < self.max_repeats - 1 then
    return
  end
  -- A window smaller than max_repeats - 1 cannot hold the count.
  local wanted = math.min(self.max_repeats - 1, self.window)
  while count(self.recent, key) < wanted do
    push_bounded(self.recent, key, self.window)
  end
end

-- The call ran, so a check before the call could not stop it. In the
-- replays, this found 259 of the 862 repeated calls that the checks before
-- the call did not find.
function Guard:check_result(tool, input, text)
  if #text < MIN_SAME_RESULT_CHARS then
    self.blocks_in_row = 0
    return M.Notice.NONE
  end
  local result_key = tool .. "\0" .. text
  local seen = count(self.results_since_edit, result_key)
  push_bounded(self.results_since_edit, result_key, SAME_RESULT_MEMORY)
  if seen + 1 < self.max_repeats then
    self.blocks_in_row = 0
    return M.Notice.NONE
  end
  if not self:count_repeat(tool, input) then
    return M.Notice.SAME_RESULT
  end
  if self.stuck_action == M.StuckAction.ASK then
    self.stuck_pending = true
  end
  return M.Notice.STUCK
end

--- Saves the result of a call, so that a block of the same call can give
--- it back, and returns a Notice. Only calls in the window or blocked can
--- be blocked again, so the results of other calls are dropped.
function Guard:record_result(tool, input, text)
  local key = call_key(tool, input)
  self:note_same_result(tool, key, text)
  local notice = self:check_result(tool, input, text)
  local keep = { [key] = true }
  for _, recent in ipairs(self.recent) do
    keep[recent] = true
  end
  for blocked in pairs(self.blocked) do
    keep[blocked] = true
  end
  for saved in pairs(self.results) do
    if not keep[saved] then
      self.results[saved] = nil
    end
  end
  self.results[key] = text
  return notice
end

--- The saved result of a call, or nil.
function Guard:result_of(tool, input)
  return self.results[call_key(tool, input)]
end

local function judge(self, tool, input, tool_kind)
  if self.halted then
    return M.Verdict.HALT
  end
  -- After an edit, a repeated read or test run can give a new result.
  if tool_kind == EDIT_KIND or M.writes_files(tool, input) then
    self:forget_results()
    return M.Verdict.ALLOW
  end

  local key = call_key(tool, input)
  if self.blocked[key] then
    return M.Verdict.HALT
  end
  if count(self.recent, key) + 1 >= self.max_repeats then
    if self.nudges >= self.max_nudges then
      if self.halt_scope == M.HaltScope.TURN then
        self.halted = true
      else
        self.blocked[key] = true
      end
      return M.Verdict.HALT
    end
    self.nudges = self.nudges + 1
    return M.Verdict.NUDGE
  end

  push_bounded(self.recent, key, self.window)
  return M.Verdict.ALLOW
end

--- Records one tool call and returns the verdict for it.
---
--- A blocked call is not recorded. Thus the next identical call is blocked
--- again, and it uses up the next nudge. When blocked calls and repeated
--- results make max_blocks_in_row in a row, the verdict is STUCK, unless
--- stuck_action is BLOCK. Only a new result ends the run.
function Guard:on_call(tool, input, tool_kind)
  if self.stuck_pending then
    self.stuck_pending = false
    return M.Verdict.STUCK
  end
  local verdict = judge(self, tool, input, tool_kind)
  if verdict == M.Verdict.ALLOW then
    return verdict
  end
  if self:count_repeat(tool, input) then
    return M.Verdict.STUCK
  end
  return verdict
end

return M
