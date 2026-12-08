-- Keeps the notes of each agent through compactions.
--
-- In the squashfs_v2 bench task at 32K, agents read the reference code,
-- compacted, lost what they read, and read it again for hours with no edit.
-- A summary keeps the plan but drops the facts that the agent read. The
-- notes keep those facts. Before an automatic compaction, the agent gets one
-- turn to save its notes, and after the compaction the notes go back into
-- its context.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

M.DEFAULTS = {
  -- Notes longer than this are cut, so that they cannot fill the context
  -- that they are meant to save. 16 KB is about 4K tokens, 3% of a 128K
  -- window. At 4 KB, a model that wrote 12 KB of notes before a compaction
  -- had them refused, and maki compacted before it could try again.
  max_bytes = 16384,
}

-- A line of notes is about this many bytes, to tell the model the limit
-- in lines.
local BYTES_PER_LINE = 80

--- The size limit in words that a model can follow while it writes.
function M.size_hint(max_bytes)
  return string.format("at most %d bytes, about %d short lines",
    max_bytes, math.floor(max_bytes / BYTES_PER_LINE))
end

-- Without the limit in this text, a model wrote 60 to 70 KB of notes in
-- one call: its turn ended in the middle of the call, and the call failed.
M.SAVE_TEXT = "[session_notes] Your context is almost full, and a summary will "
  .. "replace it. Call the `notes` tool now with the facts that you will need "
  .. "again (struct fields, sizes, file paths, line numbers) and your next "
  .. "step. Keep the notes short, %s, and do not copy code or file text into "
  .. "them. Then go on with your work."

M.RESUME_TEXT = "[session_notes] Your notes from before the summary:\n%s"

M.CUT_TEXT = "The notes are %d bytes, and the limit is %d bytes. The first %d "
  .. "bytes are saved, and the rest is lost. Keep only the facts that you will "
  .. "need again, and call `notes` again if the lost part matters."

--- Cuts text to at most max_bytes, at the end of a line if one ends in the
--- second half, and never in the middle of a UTF-8 character.
function M.cut(text, max_bytes)
  if #text <= max_bytes then
    return text
  end
  local head = text:sub(1, max_bytes)
  local line_end = head:match(".*()\n")
  if line_end and line_end > max_bytes / 2 then
    return head:sub(1, line_end - 1)
  end
  -- A byte 0x80 to 0xBF continues a UTF-8 character, so cut before the
  -- character that it is part of.
  local stop = max_bytes
  while stop > 0 do
    local next_byte = text:byte(stop + 1)
    if not next_byte or next_byte < 0x80 or next_byte > 0xBF then
      break
    end
    stop = stop - 1
  end
  return text:sub(1, stop)
end

-- A context below this share of the window has been compacted since the last
-- defer. Maki compacts at 80% of the window, and a summary is much smaller.
M.NEW_FILL_SHARE = 0.5

-- The reasons that `agent.compact.before` gives. Only an automatic
-- compaction can wait a turn for the agent to save its notes.
M.REASON_AUTO = "auto"

local Store = {}
Store.__index = Store

function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Store)
  self.max_bytes = opts.max_bytes or M.DEFAULTS.max_bytes
  assert(type(self.max_bytes) == "number" and self.max_bytes > 0,
    "max_bytes must be a positive number")
  self.agents = {}
  return self
end

function Store:agent(owner)
  local agent = self.agents[owner]
  if not agent then
    agent = { notes = "", deferred = false }
    self.agents[owner] = agent
  end
  return agent
end

--- Replaces the notes of `owner`. Returns the text for the model and true
--- when the text is an error.
--- Saves the notes. Notes over the limit are cut and saved, not refused:
--- maki gives one turn to save before it compacts, so a refusal lost them.
function Store:write(owner, text)
  local saved = M.cut(text, self.max_bytes)
  self:agent(owner).notes = saved
  if #saved < #text then
    return string.format(M.CUT_TEXT, #text, self.max_bytes, #saved), false
  end
  return string.format("Saved %d bytes of notes.", #text), false
end

function Store:read(owner)
  return self:agent(owner).notes
end

--- Decides what to do before a compaction of `owner`. Returns a table with
--- `defer` (ask the agent to save first) or `continue` (the notes to put
--- back after the summary), or nil.
--- The text that asks the agent to save its notes before a compaction.
function Store:save_text()
  return string.format(M.SAVE_TEXT, M.size_hint(self.max_bytes))
end

function Store:before_compaction(owner, reason)
  local agent = self:agent(owner)
  local result = {}
  if agent.notes ~= "" then
    -- Also set with a defer: maki can refuse the defer, for example when
    -- the window has no room for the save turn, and compact at once.
    result.continue = string.format(M.RESUME_TEXT, agent.notes)
  end
  -- One defer for each fill of the window, so that the agent updates notes
  -- that it wrote earlier. Maki also grants one defer between two
  -- compactions, so this cannot loop.
  if reason == M.REASON_AUTO and not agent.deferred then
    agent.deferred = true
    result.defer = self:save_text()
  end
  return next(result) and result or nil
end

--- Call after each turn of `owner`. Maki can refuse a defer and compact at
--- once, so a context that is small again, and not the next compaction,
--- starts a new fill. Maki sends no compaction event for a subagent, so
--- this uses the context size, which each turn reports.
function Store:on_turn(owner, context_size, context_window)
  if type(context_size) ~= "number" or type(context_window) ~= "number" or context_window <= 0 then
    return
  end
  if context_size < context_window * M.NEW_FILL_SHARE then
    self:agent(owner).deferred = false
  end
end

--- Drops the notes of each agent of a session that ended.
function Store:end_session(session_id)
  local prefix = session_id .. "/"
  for owner in pairs(self.agents) do
    if owner:sub(1, #prefix) == prefix then
      self.agents[owner] = nil
    end
  end
end

--- The key of one agent: its session, and its subagent id or "main".
function M.owner(session_id, task_id)
  return tostring(session_id) .. "/" .. tostring(task_id or "main")
end

return M
