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
| `env_listing` | Puts a list of the files in the working directory in the system prompt, so the model does not spend its first call on `ls` or `find`. |
| `build_on_edit` | Runs the project's build after each change to source code, and adds the result to the call that made the change. Off by default; see below. |
| `write_nudge` | Tells the model to write a first version after 8 calls with no code change. Off by default; see below. |
| `read_limit` | Reads the whole file when a `read` call has no `limit`, so that maki does not refuse the call. Off by default; see below. |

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

`plugin/init.lua` loads the five plugins with the default options.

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

`setup` takes a table of options for `loop_guard` and for `session_notes`. An
option that you do not give keeps its default. A package that you copy into a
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

## env_listing

maki's Environment block gives the working directory but not its files. The
plugin adds a list, breadth first, of at most 200 names. It does not list
hidden names, and it does not open `target`, `node_modules` or
`__pycache__`. maki makes the list once, when it loads the plugin.

In an A/B test on Inkling 2 Mini (99 single questions a variant, each about
a file in a Rust and C corpus), the mean number of tool calls went from 4.20
to 2.93, with 99 of 99 answers right in both. The runs that started with
`ls`, `pwd` or `find` went from 75 to 0. It was not tested on other models.

## build_on_edit and write_nudge

No A/B test of these two plugins is complete, so `setup` starts them only
when you ask for them:

```lua
require("maki_local_models").setup({
  build_on_edit = {
    timeout_secs = 60,
    commands = {
      ["/home/me/projects/firmware"] = "just check",
      ["/home/me/projects/slow"] = false,
    },
  },
  write_nudge = { every = 8 },
})
```

`build_on_edit = true` uses the default options.

`build_on_edit` learns the build command from the session. When the model runs
a build, such as `just build`, `make`, `cargo test` or `./build.sh`, the
plugin keeps that command and its directory. It runs the command again after
each later change to a C, C++, Rust, Go or Zig file or to a build file, also
when `bash` made the change. A later build replaces the command. Before the
first build, the plugin tells the model that its change is not built.

The plugin runs only the build part of a `bash` call. It does not learn a
target that has a word such as `clean`, `install`, `run` or `deploy` in its
name, or a command with a redirect to a file or a `$(...)`. When a build takes
longer than `timeout_secs`, the plugin stops it and does not run it again.

`commands` gives the build command of a project directory, which the plugin
then runs in place of a learned one. `false` stops the builds there.

`write_nudge` counts the calls since the last user message. It adds its note
at each multiple of `every` until the model changes source code.

## read_limit

No A/B test of this plugin is complete, so `setup` starts it only when you ask
for it:

```lua
require("maki_local_models").setup({ read_limit = true })
```

maki 0.8.0 refuses a `read` call that has no `limit`. Inkling 2 Mini often
gives only a path in its first calls, and then has to make the calls again. The
plugin sets `limit` to 0, which reads to the end of the file. The output limits
of maki still apply, and a `limit` that the model gives does not change.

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
