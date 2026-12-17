-- Loads the four plugins. A halt stops only the repeated call: a halt that
-- stops all tools makes a small model stop and ask, and this ends `maki -p`.
--
-- With MAKI_MODE=ask, a user answers prompts, so a model that makes blocked
-- calls again and again is stopped with a permission prompt. In other
-- modes, and when MAKI_MODE is not set, no one answers, so the guard
-- compacts the session.
local stuck_action = maki.uv.os_getenv("MAKI_MODE") == "ask" and "ask" or "compact"
require("loop_guard").setup({ halt_scope = "repeats", stuck_action = stuck_action })
require("failure_memory")
require("session_notes")
require("crate_guard")
