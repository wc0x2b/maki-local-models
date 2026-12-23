-- Tests for build_on_edit. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local case, eq = th.case, th.eq

local finder = require("build_on_edit.command")
local source = require("build_on_edit.source")
local note = require("build_on_edit.note")

local function has(text, part)
  assert(text and text:find(part, 1, true), "no " .. part .. " in " .. tostring(text))
end

-- Finding the command -------------------------------------------------------

case("find keeps only the build part of a call", function()
  local calls = {
    ["just"] = "just",
    ["just build 2>&1 | tail -20"] = "just build",
    ["just quick-test > /dev/null 2>&1; echo $?"] = "just quick-test",
    ["make -C src -j8 mksquashfs 2>&1 | head"] = "make -C src -j8 mksquashfs",
    ["make CFLAGS=\"-Wall -O2\""] = "make CFLAGS=\"-Wall -O2\"",
    ["ls && ninja -C out"] = "ninja -C out",
    ["cmake -B out && cmake --build out"] = "cmake --build out",
    ["cargo +stable clippy -- -D warnings 2>&1"] = "cargo +stable clippy -- -D warnings",
    ["cargo test --test run_all"] = "cargo test --test run_all",
    ["cargo test 2>&1 | tail -20 && cargo clippy 2>&1 | tail"] = "cargo clippy",
    ["gcc -Wall -o app main.c util.c"] = "gcc -Wall -o app main.c util.c",
    ["CC=clang timeout 60 make all"] = "CC=clang timeout 60 make all",
    ["rtk cargo test"] = "rtk cargo test",
    ["./scripts/build.sh debug"] = "./scripts/build.sh debug",
    ["sh build.sh"] = "sh build.sh",
    ["cat > a.c << 'EOF'\nint x; // make clean; make\nEOF\nmake test"] = "make test",
    ["make \\\n  all"] = "make    all",
  }
  for call, command in pairs(calls) do
    local found = finder.find(call)
    eq(found and found.command, command, call)
  end
end)

case("find refuses commands that do other work", function()
  local calls = {
    "make clean", "make install", "just --list", "just run", "just install-local", "make -n", "ninja -t clean",
    "cmake --build out --target install", "cmake -B out", "cargo run", "cargo --version", "cargo fmt", "gcc --version",
    "make > log.txt", "make $(cat targets)", "make TARGET=`date`", "make &", "ls src", "./app", "./run.sh", "bash -c 'make'",
    "python3 build.py", "echo 'a; make; b'", "echo \"make", "grep -n make Makefile", "", "# make", "cat << EOF\nmake\nEOF",
  }
  for _, call in ipairs(calls) do
    local found = finder.find(call)
    eq(found and found.command, nil, call)
  end
end)

case("find follows cd", function()
  eq(finder.find("cd sub && make").dir, "sub", "relative")
  eq(finder.find("cd /w; cd a\nmake").dir, "/w/a", "two steps")
  eq(finder.find("make").dir, nil, "no cd")
  eq(finder.find("cd \"$D\" && make"), nil, "unknown directory")
end)

-- Property: whatever stands around a build, a write never gets into the command.
case("find never returns the part that writes", function()
  math.randomseed(20261223)
  local parts = { "cat > a.c <<'EOF'\nint make;\nEOF\n", "echo x >> a.c; ", "sed -i 's/a/b/' a.c && ", "make && ",
    "cd sub && ", "rm -f a.o; ", "printf 'x;y' | tee a.c\n", "ls | " }
  for _ = 1, 2000 do
    local call = {}
    for i = 1, math.random(0, 6) do
      call[i] = parts[math.random(#parts)]
    end
    call = table.concat(call) .. "make all"
    local found = finder.find(call)
    if found then
      assert(found.command == "make" or found.command == "make all", found.command .. " from " .. call)
    end
  end
end)

case("find ends on random input", function()
  local chars = { "'", '"', "\\", "\n", "<<E", "|", "&", ";", ">", "make", " ", "E", "#", "$(" }
  for _ = 1, 5000 do
    local call = {}
    for i = 1, math.random(0, 12) do
      call[i] = chars[math.random(#chars)]
    end
    finder.find(table.concat(call))
  end
end)

-- Finding changes -----------------------------------------------------------

case("is_changed_by finds edits of source and build files", function()
  local function changed(tool, input)
    return source.is_changed_by(tool, input, "/w")
  end
  for _, path in ipairs({ "src/a.c", "a.h", "/w/src/lib.rs", "Makefile", "sub/CMakeLists.txt", "x.cpp" }) do
    eq(changed("edit", { path = path }), true, path)
  end
  for _, path in ipairs({ "README.md", "/tmp/a.c", "/work/a.c", "notes.txt", "a.cfg" }) do
    eq(changed("write", { path = path }), false, path)
  end
  eq(changed("read", { path = "a.c" }), false, "read")
  eq(changed("edit", nil), false, "no input")
  eq(changed("edit", { path = 3 }), false, "path is a number")
end)

case("is_changed_by finds bash writes", function()
  local function changed(command)
    return source.is_changed_by("bash", { command = command }, "/w")
  end
  for _, command in ipairs({
    "cat > src/a.c << 'EOF'\nint x;\nEOF", "echo '#define X' >> src/a.h", "sed -i 's/a/b/' src/a.c", "sed -E -i.bak s/a/b/ a.c",
    "printf x | tee -a src/a.c", "python3 - <<'EOF'\nopen('a.c', 'w').write('x')\nEOF", "patch -p1 < x.diff", "git apply x.diff",
  }) do
    eq(changed(command), true, command)
  end
  for _, command in ipairs({
    "cat src/a.c", "sed -n 1,40p src/a.c", "grep -n x src/*.c 2>/dev/null", "make 2>&1 | tail", "cat > /tmp/t.c <<E\nint x;\nE",
    "cat > notes.txt <<E\nsee a.c\nE", "gcc -o app a.c",
  }) do
    eq(changed(command), false, command)
  end
  eq(source.is_changed_by("bash", { command = 5 }, "/w"), false, "command is a number")
end)

-- The notes -----------------------------------------------------------------

case("result shows the problems of a C build", function()
  local text = note.result("make", 2, {
    "cc -Wall -c error.c", "a.c:3:5: error: expected ';' before 'return'", "    3 | int x", "make: *** [Makefile:4: a.o] Error 1" })
  has(text, "`make` after this change: failed with exit code 2")
  has(text, "a.c:3:5: error")
  eq(text:find("cc -Wall", 1, true), nil, "printed command left out")
end)

case("result says passed when only a file name has the word error", function()
  eq(note.result("make", 0, { "cc -Wall -c error.c" }), "[build_on_edit] `make` after this change: passed.")
end)

case("result shows the place of a Rust error and the messages of a pass", function()
  has(note.result("cargo test", 101, { "error[E0308]: mismatched types", " --> src/lib.rs:9:1", "  |" }), "src/lib.rs:9:1")
  has(note.result("make", 0, { "a.c:1:1: warning: unused variable" }), "passed, with messages")
end)

case("result shows the end of an output it does not know", function()
  has(note.result("./build.sh", 1, { "one", "bad thing" }), "bad thing")
end)

case("result keeps its limits on random output", function()
  for _ = 1, 300 do
    local lines = {}
    for i = 1, math.random(0, 60) do
      lines[i] = (math.random(2) == 1 and "a.c: error: " or "") .. ("x"):rep(math.random(0, 900))
    end
    local text = note.result("make", math.random(0, 1), lines)
    local _, count = text:gsub("\n", "")
    assert(count <= note.MAX_LINES + 1, "line limit")
    assert(#text <= note.MAX_CHARS + 200, "character limit")
  end
end)

-- The layer -----------------------------------------------------------------

local function start(opts, outcome)
  local fake = th.fake_maki()
  local env = { runs = {}, stopped = 0, outcome = outcome or { exit_code = 0 } }
  maki.uv = { cwd = function() return "/w" end }
  maki.fn = {
    jobstart = function(argv, job)
      env.runs[#env.runs + 1] = { command = argv[3], dir = job.cwd }
      for _, line in ipairs(env.outcome.lines or {}) do job.on_stderr(1, line) end
      return 1
    end,
    jobwait = function()
      if env.outcome.timeout then return nil, "timeout" end
      return { exit_code = env.outcome.exit_code }
    end,
    jobstop = function() env.stopped = env.stopped + 1 end,
  }
  package.loaded["build_on_edit"] = nil
  require("build_on_edit").setup(opts)
  local layer = fake.layers["tool.*.output"][1]
  function env.call(tool, input, result, extra)
    local ctx = { origin = "model", tool = tool, input = input, session_id = "s1" }
    for k, v in pairs(extra or {}) do ctx[k] = v end
    return layer(th.passthrough, result or { text = "ok" }, ctx).text
  end
  function env.edit(extra) return env.call("edit", { path = "a.c" }, nil, extra) end
  function env.bash(command, result, extra) return env.call("bash", { command = command }, result, extra) end
  return env
end

case("the layer learns the build and runs it after a change", function()
  local env = start(nil, { exit_code = 2, lines = { "a.c:1:1: error: bad" } })
  has(env.edit(), "not built yet")
  eq(env.edit(), "ok", "the note does not repeat at once")
  eq(env.bash("cd sub && make 2>&1 | tail"), "ok", "a build gets no note")
  has(env.edit(), "a.c:1:1: error: bad")
  eq(env.runs[1].command, "make")
  eq(env.runs[1].dir, "/w/sub")
end)

case("a call that writes and builds is learned and not run again at once", function()
  local env = start()
  eq(env.bash("cat > a.c <<E\nint x;\nE\nmake"), "ok")
  eq(#env.runs, 0, "runs")
  has(env.edit(), "passed")
end)

case("a failed build is learned, a wrong command is not", function()
  local env = start()
  env.bash("make", { text = "make: *** No rule to make target 'x'.", is_error = true })
  has(env.edit(), "not built yet")
  env.bash("just", { text = "a.c:1: error: x", is_error = true })
  has(env.edit(), "`just` after this change")
end)

case("a build that is too slow is stopped and not run again", function()
  local env = start({ timeout_secs = 5 }, { timeout = true })
  env.bash("make")
  has(env.edit(), "did not end in 5 seconds")
  eq(env.stopped, 1, "stopped")
  eq(env.edit(), "ok")
  eq(#env.runs, 1, "runs")
end)

case("a command set by the user wins, and false turns the builds off", function()
  local env = start({ commands = { ["/w"] = "just check", ["/"] = "wrong", ["/work"] = "wrong" } })
  env.bash("make")
  has(env.edit(), "`just check`")
  eq(env.runs[1].dir, "/w")
  env = start({ commands = { ["/w"] = false } })
  env.bash("make")
  eq(env.edit(), "ok")
  eq(#env.runs, 0, "runs")
end)

case("sessions, failed edits, receipts and plugin calls stay apart", function()
  local env = start()
  env.bash("make")
  has(env.edit({ session_id = "s2" }), "not built yet")
  eq(env.call("edit", { path = "a.c" }, { text = "bad", is_error = true }), "bad")
  eq(env.edit({ receipt = true }), "ok")
  eq(env.edit({ origin = "plugin" }), "ok")
  eq(env.call("read", { path = "a.c" }), "ok")
  eq(#env.runs, 0, "runs")
end)

th.finish()
