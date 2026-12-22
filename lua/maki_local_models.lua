-- Starts the five plugins of this package, with options.
--
-- plugin/init.lua calls setup with no options. To change an option, declare
-- the package with maki.pack.add and a load function. Maki then runs the
-- load function in place of plugin/init.lua, so the function must call
-- setup:
--
--   maki.pack.add({ "https://github.com/wc0x2b/maki-local-models" }, {
--     load = function()
--       require("maki_local_models").setup({ loop_guard = { stuck_action = "ask" } })
--     end,
--   })

local M = {}

M.DEFAULTS = {
  loop_guard = {
    -- A halt that stops all tools makes a small model stop and ask, and
    -- this ends `maki -p`. A halt of the repeated call lets the run go on.
    halt_scope = "repeats",
    -- No one must answer a compaction, so it works with and without a
    -- user. In replays of 56 stuck points of bench runs, Inkling 2 Mini was
    -- still stuck 5 calls later in 49% of 168 trials with a block, and in
    -- 0% with a compaction.
    stuck_action = "compact",
  },
  -- nil keeps the defaults of session_notes.
  session_notes = nil,
}

local KNOWN = { loop_guard = true, session_notes = true, path_expand = true }

-- The keys of `opts` replace the same keys of `defaults`.
local function merged(defaults, opts)
  local out = {}
  for key, value in pairs(defaults or {}) do
    out[key] = value
  end
  for key, value in pairs(opts or {}) do
    out[key] = value
  end
  return out
end

--- Starts the plugins. {opts} has a table of options for each plugin that
--- has options: `loop_guard` (see loop_guard.detector.new) and
--- `session_notes` (see session_notes.store.new). `path_expand = true` also
--- starts path_expand, which is off by default. An unknown key is an error,
--- so that a misspelled name does not go unseen.
function M.setup(opts)
  opts = opts or {}
  for key in pairs(opts) do
    if not KNOWN[key] then
      error("maki_local_models.setup: unknown key " .. tostring(key)
        .. ", use loop_guard, session_notes or path_expand", 2)
    end
  end
  require("loop_guard").setup(merged(M.DEFAULTS.loop_guard, opts.loop_guard))
  require("failure_memory")
  local session_notes = require("session_notes")
  if opts.session_notes then
    session_notes.setup(opts.session_notes)
  end
  require("crate_guard")
  require("env_listing")
  -- Not tested together with env_listing, which removes some of the same
  -- calls, so it is not on by default.
  if opts.path_expand then
    require("path_expand")
  end
end

return M
