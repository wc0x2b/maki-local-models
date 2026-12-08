-- Picks failed tool results to keep in full when maki compacts.
--
-- Before a summary, maki replaces old tool results with a placeholder. The
-- summary then loses the error text that showed why an attempt failed, and
-- the agent can try the same fix again. Lindenbauer et al. (2025), "The
-- Complexity Trap", found that summaries make agent runs about 15% longer
-- for this reason.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

M.DEFAULTS = {
  -- How many failed results to keep.
  max_kept = 4,
  -- A failed result larger than this stays collapsed. Its text costs more
  -- than the summary gains from it.
  max_result_bytes = 8192,
  -- The kept results together use no more than this.
  max_total_bytes = 16384,
}

-- Lua patterns, matched against lowercase text.
local FAILURE_PATTERNS = {
  "exit code: [1-9]",
  "error[:%[]",
  -- Not "0 failed", which a passing test summary holds.
  "[1-9]%d* failed",
  "failed to",
  "panicked",
  "traceback",
  "assertionerror",
  "not found",
}

-- Lua patterns, matched against the text as it is.
local CASE_SENSITIVE_PATTERNS = {
  "FAILED",
}

local function matches_any(text, patterns)
  for _, pattern in ipairs(patterns) do
    if text:find(pattern) then
      return true
    end
  end
  return false
end

--- True when the tool result text looks like a failure.
function M.looks_failed(text)
  if type(text) ~= "string" then
    return false
  end
  return matches_any(text:lower(), FAILURE_PATTERNS)
    or matches_any(text, CASE_SENSITIVE_PATTERNS)
end

--- True when maki marks the result as failed, or its text looks like a
--- failure. Maki 0.7.4 sets `is_error`. The text check stays because a
--- command can fail with output that maki does not mark, as a test run that
--- prints its failures.
function M.is_failure(result)
  return result.is_error == true or M.looks_failed(result.text)
end

--- Returns a new collapse list without the newest failed results.
---
--- `results` is maki's list of `{ index, bytes, text, is_error, ... }`,
--- oldest first.
--- `collapse` holds the indexes that maki picked to collapse.
function M.keep_failures(results, collapse, opts)
  opts = opts or {}
  local max_kept = opts.max_kept or M.DEFAULTS.max_kept
  local max_result_bytes = opts.max_result_bytes or M.DEFAULTS.max_result_bytes
  local max_total_bytes = opts.max_total_bytes or M.DEFAULTS.max_total_bytes

  local newest_first = {}
  for _, index in ipairs(collapse) do
    newest_first[#newest_first + 1] = index
  end
  table.sort(newest_first, function(a, b)
    return a > b
  end)

  local kept = {}
  local kept_count = 0
  local kept_bytes = 0
  for _, index in ipairs(newest_first) do
    if kept_count >= max_kept then
      break
    end
    local result = results[index]
    local bytes = result and result.bytes or math.huge
    if result and bytes <= max_result_bytes and kept_bytes + bytes <= max_total_bytes
        and M.is_failure(result) then
      kept[index] = true
      kept_count = kept_count + 1
      kept_bytes = kept_bytes + bytes
    end
  end

  local remaining = {}
  for _, index in ipairs(collapse) do
    if not kept[index] then
      remaining[#remaining + 1] = index
    end
  end
  return remaining
end

return M
