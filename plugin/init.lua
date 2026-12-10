-- Loads the four plugins. A halt stops only the repeated call: a halt that
-- stops all tools makes a small model stop and ask, and this ends `maki -p`.
require("loop_guard").setup({ halt_scope = "repeats" })
require("failure_memory")
require("session_notes")
require("crate_guard")
