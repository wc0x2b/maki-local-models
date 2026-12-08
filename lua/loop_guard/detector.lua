-- Finds tool calls that the model repeats without progress.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

M.Verdict = {
  ALLOW = "allow",
  NUDGE = "nudge",
  HALT = "halt",
}

-- What a halt blocks.
M.HaltScope = {
  -- Every call until the user sends a message. The model must report.
  TURN = "turn",
  -- Only the calls that the model repeated, until a file changes. With no
  -- user to answer, as in `maki -p`, the model can still go on.
  REPEATS = "repeats",
}

M.DEFAULTS = {
  -- How many recent calls to remember.
  window = 8,
  -- The call that makes this many identical calls in the window is blocked.
  max_repeats = 3,
  -- How many nudges the model gets before all tools stop for the turn.
  max_nudges = 1,
  halt_scope = M.HaltScope.TURN,
}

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
  assert(self.halt_scope == M.HaltScope.TURN or self.halt_scope == M.HaltScope.REPEATS,
    "unknown halt_scope: " .. tostring(self.halt_scope))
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
end

local function call_key(tool, input)
  return tool .. "\0" .. M.canonical(input)
end

--- Saves the result of a call, so that a block of the same call can give
--- it back. Only calls in the window or blocked can be blocked again, so
--- the results of other calls are dropped.
function Guard:record_result(tool, input, text)
  local key = call_key(tool, input)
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
end

--- The saved result of a call, or nil.
function Guard:result_of(tool, input)
  return self.results[call_key(tool, input)]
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

--- Records one tool call and returns the verdict for it.
---
--- A blocked call is not recorded. Thus the next identical call is blocked
--- again, and it uses up the next nudge.
function Guard:on_call(tool, input, tool_kind)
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

  self.recent[#self.recent + 1] = key
  if #self.recent > self.window then
    table.remove(self.recent, 1)
  end
  return M.Verdict.ALLOW
end

return M
