-- Stops the agent when it repeats the same tool call without progress.
--
-- Small open-weight models (for example Inkling 2 Mini) can call the same
-- tool with the same input many times when they debug. The third identical
-- call since the last file edit is blocked with a nudge. The next one stops
-- all tools until the user sends a new message, so the model must report.
--
-- Maki itself skips a call that repeats the two calls before it, before
-- any plugin layer runs, and it never stops the run. This plugin finds the
-- repeats that have other calls between them, such as read, test, read,
-- test, and it stops the tools when the model does not change approach.
--
-- A model can make a blocked call again and again. The guard then uses
-- stuck_action. With "ask", it asks the user, because only a prompt that
-- waits for the user stops the run. With "compact", it compacts the session
-- with a summary that names the repeated calls, so that the model starts
-- again from the summary.

local detector = require("loop_guard.detector")

local Verdict = detector.Verdict

local NUDGE_TEXT = "loop_guard: You called %s with the same input %d times "
  .. "since the last file edit. The result will not change. Use the result "
  .. "you have, or try a different approach. If you repeat a call again, "
  .. "all tools stop for this turn."

local REPEAT_HALT_TEXT = "loop_guard: This call is blocked until a file "
  .. "changes, because you repeated it. Its result will not change. Use the "
  .. "result you have, or make a different call."

-- A model that does not see the earlier result in its context can call
-- the blocked call again and again. In one bench run, the same two calls
-- were blocked 180 times. Thus the block gives the earlier result back.
local REPEAT_RESULT_TEXT = "\n\nThis is the result that the call gave before:\n"

-- Enough for most reads, and small enough that blocks do not fill the
-- context.
local MAX_RESULT_CHARS = 8000

-- Maki shows this to the user in the permission prompt.
local ASK_TEXT = "loop_guard: The model made %d blocked calls in a row, and "
  .. "it does not change its approach. Allow the call to let it run, or "
  .. "deny it and tell the model what to do."

-- Goes to the compaction as its instructions, with the repeated calls.
local COMPACT_TEXT = "loop_guard: The model was stuck. It repeated these "
  .. "calls, and their results did not change:\n%s\nIn the summary, write "
  .. "what these calls showed. Tell the model not to make them again, and "
  .. "end the summary with a different next step."

-- Added to a result that the tool gave before.
local SAME_RESULT_TEXT = "\n\nloop_guard: This tool gave this same result %d "
  .. "times since the last edit. Calls that give it again will not help. Use "
  .. "the result, or try a different approach."

local HALT_TEXT = "loop_guard: All tools are stopped for this turn because "
  .. "you repeated the same calls. Do not call more tools. Tell the user "
  .. "what you tried, what each attempt showed, and the cause you suspect. "
  .. "Then ask the user what to do next."

-- For each session: the guard of the main agent, and one for each
-- subagent, by task id. The calls of a subagent are not repeats of the
-- calls of its parent.
local sessions = {}

-- The task id of the subagent that made each tool call, by tool_use id.
-- The tool slots get the session id of the parent for a subagent call, and
-- no task id. TurnComplete fires before the calls of a response run, and
-- it names the subagent.
local task_of_call = {}

local guard_opts = {}

local function guard_for(ctx)
  local session = sessions[ctx.session_id]
  if not session then
    session = { main = detector.new(guard_opts), tasks = {} }
    sessions[ctx.session_id] = session
  end
  local task = task_of_call[ctx.tool_id]
  if not task then
    return session.main, nil
  end
  local guard = session.tasks[task]
  if not guard then
    guard = detector.new(guard_opts)
    session.tasks[task] = guard
  end
  return guard, task
end

-- Asks maki to compact the session, or the subagent that made the call,
-- before its next model request.
local function compact(guard, ctx, task)
  local calls = {}
  for _, call in ipairs(guard:stuck_calls()) do
    calls[#calls + 1] = "- " .. call
  end
  local ok, err = maki.session.request_compact({
    session = ctx.session_id,
    task = task,
    instructions = string.format(COMPACT_TEXT, table.concat(calls, "\n")),
  })
  if not ok then
    -- For example, a compaction is already queued. The call is still blocked.
    maki.log.warn("loop_guard: cannot compact: " .. tostring(err))
    return
  end
  maki.log.warn("loop_guard: compact on " .. ctx.tool .. (task and " in a subagent" or ""))
  if task then
    -- A subagent fires no CompactionDone, so forget its results now. The
    -- compaction runs before the next request of the subagent.
    guard:after_compaction()
  end
end

local function repeat_halt(guard, ctx, input)
  local result = guard:result_of(ctx.tool, input)
  if not result then
    return REPEAT_HALT_TEXT
  end
  return REPEAT_HALT_TEXT .. REPEAT_RESULT_TEXT .. result:sub(1, MAX_RESULT_CHARS)
end

maki.api.set_slot("tool.*.input", function(prev, input, ctx)
  -- Calls made inside `batch` or `code_execution` are part of a call that
  -- this layer already counted.
  if ctx.origin ~= "model" then
    return prev(input, ctx)
  end

  local guard, task = guard_for(ctx)
  local verdict = guard:on_call(ctx.tool, input, ctx.tool_kind)
  local asks = verdict == Verdict.STUCK and guard.stuck_action == detector.StuckAction.ASK
  if verdict ~= Verdict.ALLOW and not asks and ctx.tool_id then
    -- A blocked call gets no output, so the output layer cannot forget it.
    task_of_call[ctx.tool_id] = nil
  end
  if verdict == Verdict.STUCK then
    if asks then
      maki.log.warn("loop_guard: ask on " .. ctx.tool)
      return nil, { ask = string.format(ASK_TEXT, guard.max_blocks_in_row) }
    end
    compact(guard, ctx, task)
    return nil, repeat_halt(guard, ctx, input)
  end
  if verdict == Verdict.NUDGE then
    maki.log.warn("loop_guard: nudge on " .. ctx.tool)
    return nil, string.format(NUDGE_TEXT, ctx.tool, guard.max_repeats)
  end
  if verdict == Verdict.HALT then
    maki.log.warn("loop_guard: halt on " .. ctx.tool)
    if guard.halt_scope == detector.HaltScope.REPEATS then
      return nil, repeat_halt(guard, ctx, input)
    end
    return nil, HALT_TEXT
  end
  return prev(input, ctx)
end)

maki.api.set_slot("tool.*.output", function(prev, out, ctx)
  -- A receipt of a call moved to the background is not its result.
  if not sessions[ctx.session_id] or ctx.origin ~= "model" or ctx.receipt or not out then
    return prev(out, ctx)
  end
  local guard, task = guard_for(ctx)
  if ctx.tool_id then
    task_of_call[ctx.tool_id] = nil
  end
  -- Check edits first: the result of an edit is a diff, with no text.
  if ctx.tool_kind == "edit" then
    if not out.is_error then
      guard:edit_succeeded()
    end
    guard:note_new_result()
    return prev(out, ctx)
  end
  if out.is_error or type(out.text) ~= "string" then
    guard:note_new_result()
    return prev(out, ctx)
  end
  local notice = guard:record_result(ctx.tool, ctx.input, out.text)
  if notice == detector.Notice.NONE then
    return prev(out, ctx)
  end
  maki.log.warn("loop_guard: same result on " .. ctx.tool)
  if notice == detector.Notice.STUCK and guard.stuck_action == detector.StuckAction.COMPACT then
    compact(guard, ctx, task)
  end
  out.text = out.text .. string.format(SAME_RESULT_TEXT, guard.max_repeats - 1)
  return prev(out, ctx)
end)

maki.api.set_slot("agent.user_message", function(prev, msg, ctx)
  local session = sessions[ctx.session_id]
  if session then
    session.main:reset()
  end
  return prev(msg, ctx)
end)

maki.api.create_autocmd("TurnComplete", {
  callback = function(ev)
    local task, message = ev.data.id, ev.data.message
    if not task or type(message) ~= "table" or type(message.content) ~= "table" then
      return
    end
    for _, block in ipairs(message.content) do
      if block.type == "tool_use" and block.id then
        task_of_call[block.id] = task
      end
    end
  end,
})

-- A compaction takes the earlier results from the context, so the model
-- must call again to see them. Without this, the guard blocked such reads
-- of the same lines up to 38 times in one bench run.
maki.api.create_autocmd("CompactionDone", {
  callback = function(ev)
    local session = sessions[ev.data.session_id]
    if session then
      session.main:after_compaction()
    end
  end,
})

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    sessions[ev.data.session_id] = nil
  end,
})

local M = {}

--- Sets the options of the guards for new sessions, for example
--- `require("loop_guard").setup({ halt_scope = "repeats" })`. The options
--- are those of loop_guard.detector.new.
function M.setup(opts)
  guard_opts = opts or {}
  -- Check the options now, not at the first tool call.
  detector.new(guard_opts)
end

return M
