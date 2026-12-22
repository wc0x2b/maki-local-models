-- Tests for check_on_edit. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")

local case = th.case
local eq = th.eq

local policy = require("check_on_edit.policy")

case("written finds Rust edits by the file tools", function()
  eq(policy.written("edit", { path = "src/lib.rs" }), "src/lib.rs", "edit")
  eq(policy.written("write", { path = "/w/Cargo.toml" }), "/w/Cargo.toml", "manifest")
  eq(policy.written("edit", { path = "README.md" }), nil, "not Rust")
  eq(policy.written("read", { path = "src/lib.rs" }), nil, "read")
  eq(policy.written("edit", nil), nil, "no input")
  eq(policy.written("edit", { path = 3 }), nil, "path not text")
end)

case("written finds bash writes of Rust files", function()
  local writes = {
    "cat > src/lib.rs << 'EOF'\nfn main() {}\nEOF",
    "sed -i 's/a/b/' src/door.rs",
    "python3 - <<'EOF'\ns = open('src/door.rs').read()\nopen('src/door.rs', 'w').write(s)\nEOF",
    "python3 -c \"import pathlib; pathlib.Path('src/a.rs').write_text('x')\"",
    "printf 'x' | tee src/a.rs",
    "echo 'fn x() {}' >> src/lib.rs",
  }
  for _, cmd in ipairs(writes) do
    eq(policy.written("bash", { command = cmd }), "", cmd)
  end
end)

case("written leaves reads, builds and other files alone", function()
  local others = {
    "cat src/lib.rs",
    "sed -n 1,40p src/lib.rs",
    "grep -n fn src/*.rs 2>/dev/null",
    "cargo test 2>&1 | tail -20",
    "cat > notes.txt << 'EOF'\nx\nEOF",
    "cargo fmt && sed -i 's/a/b/' src/lib.rs",
    "ls src > /dev/null",
  }
  for _, cmd in ipairs(others) do
    eq(policy.written("bash", { command = cmd }), nil, cmd)
  end
  eq(policy.written("bash", { command = 5 }), nil, "command not text")
end)

case("crate_root finds the nearest manifest and stays under the top", function()
  local manifests = { ["/w"] = true, ["/w/crates/a"] = true }
  local has = function(d) return manifests[d] == true end
  eq(policy.crate_root("/w/crates/a/src", "/w", has), "/w/crates/a", "member crate")
  eq(policy.crate_root("/w/src/x", "/w", has), "/w", "root crate")
  eq(policy.crate_root("/w/src", "/w/src", has), nil, "not above the top")
  eq(policy.crate_root("/other/src", "/w", has), nil, "outside the top")
end)

case("note says when the check is clean", function()
  eq(policy.note(0, {}), "[check_on_edit] cargo check after this change: no errors and no warnings.", "clean")
end)

case("note lists errors before warnings", function()
  local text = policy.note(101, {
    "src/lib.rs:3:5: warning: unused variable: `x`",
    "src/lib.rs:9:1: error[E0308]: mismatched types",
    "error: could not compile `door` (lib) due to 1 previous error",
  })
  local lines = {}
  for l in text:gmatch("[^\n]+") do lines[#lines + 1] = l end
  eq(lines[1], "[check_on_edit] cargo check after this change: 1 errors, 1 warnings:", "head")
  eq(lines[2], "src/lib.rs:9:1: error[E0308]: mismatched types", "error first")
  eq(lines[3], "src/lib.rs:3:5: warning: unused variable: `x`", "then warning")
  eq(#lines, 3, "the summary line is not an error line")
end)

case("note shows warnings of a check that passed", function()
  local text = policy.note(0, { "src/a.rs:1:1: warning: function `f` is never used" })
  eq(text:match("^[^\n]+"), "[check_on_edit] cargo check after this change: no errors, 1 warnings:", "head")
end)

case("note shows the end of an output with no short-format lines", function()
  local text = policy.note(101, { "error: failed to parse manifest at `/w/Cargo.toml`", "", "Caused by:", "  bad key" })
  eq(text:find("bad key", 1, true) ~= nil, true, "tail shown")
end)

-- Property test: the note keeps to its limits and counts what it hides.
case("note keeps its limits on random output", function()
  math.randomseed(20261222)
  for _ = 1, 300 do
    local lines, n = {}, math.random(0, 60)
    for i = 1, n do
      local kind = ({ "error[E0", "warning", "note" })[math.random(1, 3)]
      local filler = string.rep("x", math.random(0, 200))
      lines[i] = string.format("src/f%d.rs:%d:1: %s: %s", i, i, kind, filler)
    end
    local code = math.random(0, 1) == 0 and 0 or 101
    local text = policy.note(code, lines)
    local body = {}
    for l in text:gmatch("[^\n]+") do body[#body + 1] = l end
    local shown = 0
    for i = 2, #body do
      if not body[i]:match("^%(%d+ more lines") then shown = shown + 1 end
    end
    eq(shown <= policy.MAX_LINES, true, "line limit")
    local head_and_shown = #body[1]
    for i = 2, 1 + shown do head_and_shown = head_and_shown + #body[i] + 1 end
    eq(head_and_shown <= policy.MAX_CHARS + 1, true, "char limit")
  end
end)

case("the layer adds the note to a Rust edit and leaves other results alone", function()
  local fake = th.fake_maki()
  local manifests = { ["/w"] = true }
  maki.uv = { cwd = function() return "/w" end }
  maki.fs = { metadata = function(p)
    local dir = p:match("^(.*)/Cargo%.toml$")
    return dir and manifests[dir] and { is_file = true } or nil
  end }
  local ran = {}
  maki.fn = {
    jobstart = function(cmd, opts)
      ran[#ran + 1] = opts.cwd
      opts.on_stderr(1, "src/lib.rs:2:1: error[E0425]: cannot find value `y`")
      return 1
    end,
    jobwait = function() return { exit_code = 101 } end,
  }
  package.loaded["check_on_edit"] = nil
  require("check_on_edit")
  local layer = fake.layers["tool.*.output"][1]
  local function call(tool, input, result, extra)
    local ctx = { origin = "model", tool = tool, input = input }
    for k, v in pairs(extra or {}) do ctx[k] = v end
    return layer(th.passthrough, result, ctx)
  end
  local out = call("edit", { path = "src/lib.rs" }, { text = "ok" })
  eq(out.text:find("1 errors", 1, true) ~= nil, true, "note added")
  eq(ran[1], "/w", "ran in the crate")
  eq(call("read", { path = "src/lib.rs" }, { text = "x" }).text, "x", "read unchanged")
  eq(call("edit", { path = "src/lib.rs" }, { text = "bad", is_error = true }).text, "bad", "failed edit unchanged")
  eq(call("edit", { path = "src/lib.rs" }, { text = "x" }, { origin = "plugin" }).text, "x", "plugin call unchanged")
  eq(#ran, 1, "cargo ran once")
end)

th.finish()
