# maki-local-models

Plugins for [maki](https://maki.sh) that help small local models finish long
tasks. I tested them with Inkling 2 Mini (`thinkingmachines/inkling-2-mini`)
at a 128K context window.

| Plugin | What it does |
|---|---|
| `session_notes` | Gives the model a `notes` tool. The notes stay when a compaction replaces the context. |
| `loop_guard` | Blocks the third call with the same input since the last file edit, and gives the earlier result back. |
| `failure_memory` | Keeps the newest failed tool results in full when maki compacts, so the summary can say why each attempt failed. |

## Install

Add this to `~/.config/maki/init.lua`:

```lua
maki.pack.add({ "https://github.com/wc0x2b/maki-local-models" })
```

Start the maki TUI one time to approve the install and the permissions.
`maki -p` does not ask, so it does not load a package that waits for approval.

To install without network access, copy the `plugin.toml` file and the
`plugin` and `lua` directories to
`~/.local/share/maki/site/pack/<group>/start/maki-local-models/`. With
`just install-local`, the group is `wc0x2b`. maki loads a package that you
copy there with the permissions that its `plugin.toml` asks for, and it does
not ask you to approve them.

`plugin/init.lua` loads the three plugins. `loop_guard` uses
`halt_scope = "repeats"`, so a block stops only the repeated call.

## Permissions

The package asks for each permission except `input`. `loop_guard` puts a layer
on each tool call, and maki skips a layer on a tool unless the plugin has the
permissions of that tool. A tool that declares no permissions, such as an MCP
tool, needs all of them except `agent` and `input`. `plugin.toml` gives the
details.

## Results

The test task adds squashfs v2 read support to the backhand Rust crate. The
prompt names only the two C files of the reference. A run passes when 6 hidden
tests and `cargo clippy -- -D warnings` pass. All runs below used low
reasoning (`always_thinking = "low"`) and the same `AGENTS.md` rules.

| Config | Runs | Passed | Tool calls | Time |
|---|---|---|---|---|
| All three plugins | 2 | 2 | 216 and 475 | 13 and 25 min |
| No `failure_memory` | 2 | 2 | 507 and 332 | 31 and 18 min |
| No `session_notes` | 2 | 2 | 544 and 901 | 24 and 45 min |

Each config has only 2 runs, and runs of one config can differ a lot. Without
`session_notes`, the runs used more tool calls, because the model read the
reference again after each compaction. The two runs do not show an effect of
`failure_memory`.

## Settings that help with these plugins

These settings are not part of the package. Put them in your `init.lua`:

- `always_thinking = "low"`. With no config, maki starts with thinking off,
  and no run passed the task. At high reasoning, Inkling 2 Mini repeated one
  sentence in its reasoning until the output limit cut the turn.
- `agent = { max_continuation_turns = 100000 }`. In maki 0.7.4, the first turn
  that the output limit cuts after turn 3 ends the run, because the setting
  counts all turns of a run, not cut turns in a row.

## Tests

The tests run on LuaJIT, as maki does:

```sh
just quick-test
```
