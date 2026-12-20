# maki-local-models

Plugins for [maki](https://maki.sh) that help small local models finish long
tasks. I tested them with Inkling 2 Mini (`thinkingmachines/inkling-2-mini`)
at a 128K context window.

| Plugin | What it does |
|---|---|
| `session_notes` | Gives the model a `notes` tool. The notes stay when a compaction replaces the context. |
| `loop_guard` | Blocks the third call with the same input since the last file edit, and gives the earlier result back. Tells the model when a tool gives the same result a third time. After 3 such repeats in a row, it asks the user or compacts the session. |
| `failure_memory` | Keeps the newest failed tool results in full when maki compacts, so the summary can say why each attempt failed. |
| `crate_guard` | Tells the model when no `mod` line names Rust files that it wrote, so `cargo check` does not compile them. After two notes, it refuses more writes into that module until the line is there. |
| `index_outline` | Adds the `index` outline of a source file with 150 or more lines to the first `read` of it, so the model gets the line range of each function and type. It acts on the code languages of maki's `index`, such as Rust, C, C++, Python, Go and TypeScript. |
| `read_defaults` | Fills in a `read` call's missing `offset` and `limit`, and turns numbers that came as text into numbers. Inkling 2 Mini often leaves out `limit`, and `read` then fails. |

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

`plugin/init.lua` loads the six plugins with the default options.

## Options

To change an option, declare the package with `maki.pack.add` and a `load`
function. Maki runs the `load` function in place of `plugin/init.lua`, so the
function must call `setup`:

```lua
maki.pack.add({ "https://github.com/wc0x2b/maki-local-models" }, {
  load = function()
    require("maki_local_models").setup({
      loop_guard = { stuck_action = "ask" },
    })
  end,
})
```

`setup` takes a table of options for `loop_guard`, `session_notes` and
`index_outline`. `index_outline = false` or `read_defaults = false` leaves that
plugin out. An option that you do not give keeps its default. A package that you copy into a
package directory, or load with `maki.packadd`, gets the default options.

The options of `loop_guard`:

| Option | Default | What it does |
|---|---|---|
| `window` | 16 | How many recent calls and results the guard compares. |
| `max_repeats` | 3 | The call that makes this many identical calls is blocked. |
| `max_nudges` | 1 | How many warnings the model gets before a halt. |
| `halt_scope` | `"repeats"` | `"repeats"` blocks only the repeated call. `"turn"` blocks all calls until the next user message. |
| `max_blocks_in_row` | 3 | How many blocked calls or repeated results in a row make the model stuck. |
| `stuck_action` | `"compact"` | What to do when the model is stuck. |

The values of `stuck_action`:

- `"compact"`: maki compacts the session, and the summary names the repeated
  calls. In replays of 56 stuck points of bench runs, Inkling 2 Mini was
  still stuck 5 calls later in 49% of 168 trials with a block, and in 0% with
  a compaction.
- `"ask"`: maki shows a permission prompt and waits for the user. `maki -p`,
  even with `--yolo`, has no user to ask, so maki refuses the call and tells
  the model not to try it again. No bench run compares `"ask"` with
  `"compact"`.
- `"block"`: the guard only blocks the calls.

maki PR #2026 (read and index guidance, required offset) does the work of
`index_outline` in another way. Once that PR is in your maki, leave
`index_outline` out:

```lua
require("maki_local_models").setup({ index_outline = false })
```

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
reasoning (`always_thinking = "low"`) and `AGENTS.md` rules that tell the
model to work in small steps and to keep facts in its notes.

| Config | Runs | Passed | Tool calls | Time |
|---|---|---|---|---|
| A: the three plugins and two other guards | 2 | 2 | 180 and 185 | 6 and 18 min |
| B: A without `session_notes` and the notes rule | 2 | 2 | 544 and 901 | 24 and 45 min |
| C: the three plugins | 2 | 2 | 216 and 475 | 13 and 25 min |
| D: C without `failure_memory` | 2 | 2 | 507 and 332 | 31 and 18 min |

`crate_guard` came later, from runs that never added `mod v2` to the crate
root. Those runs wrote 2000 or more lines that `cargo check` did not compile,
and read the reference again and again. These runs used the same `AGENTS.md`
as the four configs above, and maki 0.7.4:

| Config | Runs | Passed | Time |
|---|---|---|---|
| E: A with `max_continuation_turns` raised | 2 | 0 | stopped at 41 min, no build |
| F: E with an `AGENTS.md` rule to add the `mod` line first | 4 | 4 | 13, 14, 15 and 20 min |
| G: E with `crate_guard` | 2 | 2 | 7 and 31 min |

The two other guards in A never acted. Each config has only 2 runs, and runs
of one config can differ a lot. Without `session_notes`, the runs used 3 to 5
times as many tool calls, because the model read the reference again after
each compaction. The runs do not show an effect of `failure_memory`.

[A study in Inkling](https://wc0x2b.github.io/a-study-in-inkling/) gives the
full results, the prompt, the config files and the steps to run the task.

### index_outline and read_defaults

These came from an A/B test of single questions about large Rust and C files
(squashfs-tools and backhand), with Qwen3.6-35B-A3B and Inkling 2 Mini on
llama-server, 34 to 100 runs for each config. The metric is the number of tool
calls before the right answer. Only Rust and C were measured; `index_outline`
also acts on the other code languages of maki's `index`.

- `index_outline` cut Qwen's calls from 3.26 to 2.15 a question on maki's
  `index` of 0.7.4. On a maki with PR #2026 it gave no gain: 1.84 against
  1.88.
- `read_defaults`: Inkling left out `limit` in 18 of 148 `read` calls, and
  each such call failed. With the plugin, its calls went from 4.68 to 4.26 a
  question, which is within the noise of 66 runs.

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

## License

Licensed under either of [Apache License, Version 2.0](LICENSE-APACHE) or
[MIT license](LICENSE-MIT), at your option.

Unless you explicitly state otherwise, any contribution intentionally
submitted for inclusion in this work by you, as defined in the Apache-2.0
license, shall be dual licensed as above, without any additional terms or
conditions.
