-- Keeps the newest failed tool results in full when maki compacts, so the
-- summary can say why each attempt failed. See failure_memory/select.lua.

local keep_failures = require("failure_memory.select").keep_failures

maki.api.set_slot("agent.compact.prepare", function(prev, prep, ctx)
  local before = #prep.collapse
  prep.collapse = keep_failures(prep.results, prep.collapse)
  -- The log shows if the plugin changes a compaction. Without it, the plugin
  -- leaves no sign in a run.
  maki.log.info(string.format("failure_memory: kept %d of %d collapsed results",
    before - #prep.collapse, before))
  return prev(prep, ctx)
end)
