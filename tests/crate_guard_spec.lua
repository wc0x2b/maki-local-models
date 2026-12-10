-- Tests for crate_guard. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local detector = require("crate_guard.detector")

local case = th.case
local eq = th.eq

--- Runs find_missing on a crate given as a map from file to text.
local function missing_in(crate)
  local files = {}
  for file in pairs(crate) do
    files[#files + 1] = file
  end
  table.sort(files)
  return detector.find_missing(files, function(file)
    return crate[file]
  end)
end

local function summary(missing)
  local parts = {}
  for _, item in ipairs(missing) do
    parts[#parts + 1] = string.format("%s:%s:%s:%d", item.parent, item.name, item.target, item.files)
  end
  return table.concat(parts, " ")
end

-- mod_lines ----------------------------------------------------------------

case("mod lines with visibility and attributes are found", function()
  local text = table.concat({
    "mod a;",
    "pub mod b;",
    "pub(crate) mod c;",
    "pub(in crate::x) mod d;",
    '#[cfg(feature = "v3")]',
    "pub mod e;",
    '#[cfg(feature = "v2")] pub mod f;',
    "  mod g ;",
  }, "\n")
  local names = {}
  for _, decl in ipairs(detector.mod_lines(text)) do
    names[#names + 1] = decl.name
  end
  eq(table.concat(names, ","), "a,b,c,d,e,f,g", "names")
end)

case("inline modules, comments and other items are not mod lines", function()
  local text = table.concat({
    "mod tests {",
    "// mod old;",
    "/// mod doc;",
    "use crate::module;",
    "let modx = 1;",
    "fn mod_name() {}",
    "mod r#type;",
  }, "\n")
  eq(#detector.mod_lines(text), 0, "count")
end)

case("a path attribute goes with the next mod line only", function()
  local text = table.concat({
    '#[path = "other/x.rs"]',
    '#[cfg(feature = "x")]',
    "mod x;",
    "mod y;",
    '#[path = "lost.rs"]',
    "fn f() {}",
    "mod z;",
  }, "\n")
  local decls = detector.mod_lines(text)
  eq(#decls, 3, "count")
  eq(decls[1].path, "other/x.rs", "x path")
  eq(decls[2].path, nil, "y path")
  eq(decls[3].path, nil, "z path")
end)

case("empty text has no mod lines", function()
  eq(#detector.mod_lines(""), 0, "count")
end)

-- find_missing ---------------------------------------------------------------

case("a crate whose files are all reached has nothing missing", function()
  local missing = missing_in({
    ["lib.rs"] = "pub mod v3;\nmod util;",
    ["util.rs"] = "",
    ["v3/mod.rs"] = "pub mod inode;\npub mod filesystem;",
    ["v3/inode.rs"] = "",
    ["v3/filesystem/mod.rs"] = "pub mod reader;",
    ["v3/filesystem/reader.rs"] = "",
  })
  eq(#missing, 0, "missing")
end)

case("a new module directory with no mod line is one entry", function()
  local missing = missing_in({
    ["lib.rs"] = "pub mod v3;",
    ["v3/mod.rs"] = "",
    ["v2/mod.rs"] = "pub mod inode;\npub mod filesystem;",
    ["v2/inode.rs"] = "",
    ["v2/filesystem/mod.rs"] = "pub mod reader;",
    ["v2/filesystem/reader.rs"] = "",
  })
  eq(summary(missing), "lib.rs:v2:v2/:4", "missing")
end)

case("a new module directory with no mod.rs is found", function()
  local missing = missing_in({
    ["lib.rs"] = "",
    ["v2/inode.rs"] = "",
    ["v2/dir.rs"] = "",
  })
  eq(summary(missing), "lib.rs:v2:v2/:2", "missing")
end)

case("a missing mod line in a nested mod.rs names that file", function()
  local missing = missing_in({
    ["lib.rs"] = "pub mod v2;",
    ["v2/mod.rs"] = "pub mod inode;",
    ["v2/inode.rs"] = "",
    ["v2/filesystem/mod.rs"] = "pub mod reader;",
    ["v2/filesystem/reader.rs"] = "",
  })
  eq(summary(missing), "v2/mod.rs:filesystem:v2/filesystem/:2", "missing")
end)

case("a single new file is shown as that file", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a.rs"] = "",
    ["b.rs"] = "",
  })
  eq(summary(missing), "lib.rs:b:b.rs:1", "missing")
end)

case("children of a non-mod.rs file are under its stem", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a.rs"] = "mod b;",
    ["a/b.rs"] = "",
    ["a/c.rs"] = "",
  })
  eq(summary(missing), "a.rs:c:a/c.rs:1", "missing")
end)

case("a module file and its directory are one entry", function()
  local missing = missing_in({
    ["lib.rs"] = "",
    ["v2.rs"] = "mod inode;",
    ["v2/inode.rs"] = "",
  })
  eq(summary(missing), "lib.rs:v2:v2/:2", "missing")
end)

case("a path attribute reaches its file", function()
  local missing = missing_in({
    ["lib.rs"] = '#[path = "impls/v2_impl.rs"]\nmod v2;',
    ["impls/v2_impl.rs"] = "",
  })
  eq(#missing, 0, "missing")
end)

case("a path attribute with .. is resolved", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a/mod.rs"] = '#[path = "../shared/x.rs"]\nmod x;',
    ["shared/x.rs"] = "",
  })
  eq(#missing, 0, "missing")
end)

case("main.rs is a root when there is no lib.rs", function()
  local missing = missing_in({
    ["main.rs"] = "mod cli;",
    ["cli.rs"] = "",
    ["extra.rs"] = "",
  })
  eq(summary(missing), "main.rs:extra:extra.rs:1", "missing")
end)

case("lib.rs is the parent when both roots exist", function()
  local missing = missing_in({
    ["lib.rs"] = "",
    ["main.rs"] = "",
    ["extra.rs"] = "",
  })
  eq(summary(missing), "lib.rs:extra:extra.rs:1", "missing")
end)

case("files of binaries under bin/ are not missing", function()
  local missing = missing_in({
    ["lib.rs"] = "",
    ["bin/tool.rs"] = "mod helper;",
    ["bin/other/main.rs"] = "",
    ["bin/other/args.rs"] = "",
  })
  eq(#missing, 0, "missing")
end)

case("a directory with no crate root gives nothing", function()
  local missing = missing_in({
    ["a.rs"] = "",
    ["b/mod.rs"] = "",
  })
  eq(#missing, 0, "missing")
end)

case("an empty file list gives nothing", function()
  eq(#detector.find_missing({}, function() return nil end), 0, "missing")
end)

case("a file that cannot be read reaches nothing", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a/mod.rs"] = false,
    ["a/b.rs"] = "",
  })
  eq(summary(missing), "a/mod.rs:b:a/b.rs:1", "missing")
end)

case("a mod cycle through path attributes ends", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a.rs"] = '#[path = "../lib.rs"]\nmod back;',
  })
  eq(#missing, 0, "missing")
end)

case("entries are sorted by parent, then name", function()
  local missing = missing_in({
    ["lib.rs"] = "mod a;",
    ["a/mod.rs"] = "",
    ["a/z.rs"] = "",
    ["y.rs"] = "",
    ["x/mod.rs"] = "",
  })
  eq(summary(missing), "a/mod.rs:z:a/z.rs:1 lib.rs:x:x/:1 lib.rs:y:y.rs:1", "missing")
end)

-- Generated crates: a module tree where each module is declared or not, at
-- random. A file is missing exactly when it or one of its parents has no line.
case("generated module trees agree with a direct count", function()
  math.randomseed(1939)
  for _ = 1, 300 do
    local crate = { ["lib.rs"] = "" }
    local expected_missing = 0
    local function add(parent_file, dir, depth, parent_declared)
      for index = 1, math.random(0, 3) do
        local name = "m" .. depth .. "_" .. index
        local declared = math.random() < 0.7
        if declared then
          crate[parent_file] = crate[parent_file] .. "mod " .. name .. ";\n"
        end
        local file
        if depth < 3 and math.random() < 0.5 then
          file = dir .. name .. "/mod.rs"
          crate[file] = ""
          if not (declared and parent_declared) then
            expected_missing = expected_missing + 1
          end
          add(file, dir .. name .. "/", depth + 1, declared and parent_declared)
        else
          file = dir .. name .. ".rs"
          crate[file] = ""
          if not (declared and parent_declared) then
            expected_missing = expected_missing + 1
          end
        end
      end
    end
    add("lib.rs", "", 1, true)
    local total = 0
    for _, item in ipairs(missing_in(crate)) do
      total = total + item.files
    end
    eq(total, expected_missing, "missing files")
  end
end)

-- plugin -------------------------------------------------------------------

--- Loads crate_guard with a fake file system. `tree` maps a path under /repo to its text.
local function load_with(tree)
  local fake = th.load_plugin("crate_guard")
  fake.scans = 0
  maki.uv = { cwd = function() return "/repo" end }
  maki.fs = {
    dir = function(path, opts)
      fake.scans = fake.scans + 1
      local prefix = path .. "/"
      local out = {}
      local seen = {}
      for file in pairs(tree) do
        if file:sub(1, #prefix) == prefix then
          local rel = file:sub(#prefix + 1)
          local parts = {}
          for part in rel:gmatch("[^/]+") do
            parts[#parts + 1] = part
          end
          if #parts <= opts.depth then
            out[#out + 1] = { rel, "file" }
          end
          for depth = 1, math.min(#parts - 1, opts.depth) do
            local sub = table.concat(parts, "/", 1, depth)
            if not seen[sub] then
              seen[sub] = true
              out[#out + 1] = { sub, "directory" }
            end
          end
        end
      end
      if #out == 0 then
        return nil, "dir: path does not exist: " .. path
      end
      return out
    end,
    read = function(path)
      return tree[path]
    end,
  }
  return fake
end

local ORPHAN_TREE = {
  ["/repo/Cargo.toml"] = "[workspace]",
  ["/repo/backhand/Cargo.toml"] = "[package]",
  ["/repo/backhand/src/lib.rs"] = "pub mod v3;",
  ["/repo/backhand/src/v3/mod.rs"] = "",
  ["/repo/backhand/src/v2/mod.rs"] = "pub mod inode;",
  ["/repo/backhand/src/v2/inode.rs"] = "",
  ["/repo/target/debug/build.rs"] = "",
}

local function call(fake, tool, text, ctx)
  ctx = ctx or {}
  ctx.tool = tool
  ctx.origin = ctx.origin or "model"
  ctx.session_id = ctx.session_id or "s1"
  return fake.slots["tool.*.output"](th.passthrough, { text = text }, ctx)
end

case("a write call gets a note about the missing mod line", function()
  local fake = load_with(ORPHAN_TREE)
  local out = call(fake, "bash", "copied")
  assert(out.text:find("^crate_guard: `cargo check` does not compile "
    .. "backhand/src/v2/ %(2 files%), because backhand/src/lib.rs has no `mod v2;`"), out.text)
  assert(out.text:find("\n\ncopied$"), out.text)
end)

case("the note comes again only after a few calls", function()
  local fake = load_with(ORPHAN_TREE)
  local noted = {}
  for index = 1, 11 do
    noted[index] = call(fake, "write", "ok").text ~= "ok"
  end
  local pattern = {}
  for index = 1, 11 do
    pattern[index] = noted[index] and "y" or "-"
  end
  eq(table.concat(pattern), "y----y----y", "notes")
end)

case("each session has its own count", function()
  local fake = load_with(ORPHAN_TREE)
  assert(call(fake, "write", "ok", { session_id = "a" }).text ~= "ok")
  assert(call(fake, "write", "ok", { session_id = "b" }).text ~= "ok")
end)

case("a crate with all its mod lines gets no note", function()
  local tree = {}
  for path, text in pairs(ORPHAN_TREE) do
    tree[path] = text
  end
  tree["/repo/backhand/src/lib.rs"] = "pub mod v3;\npub mod v2;"
  local fake = load_with(tree)
  eq(call(fake, "bash", "ok").text, "ok", "text")
end)

case("read tools, receipts and calls from plugins are not checked", function()
  local fake = load_with(ORPHAN_TREE)
  eq(call(fake, "read", "ok").text, "ok", "read")
  eq(call(fake, "bash", "ok", { receipt = true }).text, "ok", "receipt")
  eq(call(fake, "bash", "ok", { origin = "plugin" }).text, "ok", "plugin")
  eq(fake.scans, 0, "scans")
end)

case("an output with no text is passed on as it is", function()
  local fake = load_with(ORPHAN_TREE)
  local out = fake.slots["tool.*.output"](th.passthrough, nil,
    { tool = "bash", origin = "model", session_id = "s1" })
  eq(out, nil, "out")
end)

case("a scan error is logged and the output is kept", function()
  local fake = load_with(ORPHAN_TREE)
  maki.fs.dir = function()
    error("disk gone")
  end
  eq(call(fake, "bash", "ok").text, "ok", "text")
  assert(fake.warnings[1]:find("crate_guard: scan failed"), fake.warnings[1])
end)

case("a directory with no Cargo.toml gets no note", function()
  local fake = load_with({ ["/repo/src/lib.rs"] = "", ["/repo/src/a.rs"] = "" })
  eq(call(fake, "bash", "ok").text, "ok", "text")
end)

case("session end clears the count", function()
  local fake = load_with(ORPHAN_TREE)
  assert(call(fake, "write", "ok").text ~= "ok")
  eq(call(fake, "write", "ok").text, "ok", "second call")
  fake.autocmds.SessionEnd({ data = { session_id = "s1" } })
  assert(call(fake, "write", "ok").text ~= "ok", "after session end")
end)

--- Sends one call through the input layer. Returns the value and the reason of a refusal.
local function run_input(fake, tool, input, ctx)
  ctx = ctx or {}
  ctx.tool = tool
  ctx.origin = ctx.origin or "model"
  ctx.session_id = ctx.session_id or "s1"
  return fake.slots["tool.*.input"](th.passthrough, input, ctx)
end

--- Gives the model two notes about the missing `mod v2;`, 5 calls apart.
local function ignore_two_notes(fake)
  for _ = 1, 6 do
    call(fake, "bash", "ok")
  end
end

local V2_WRITE = { command = "cat > backhand/src/v2/data.rs << 'EOF'\nfn f() {}\nEOF" }

case("writes into the module are run after one note", function()
  local fake = load_with(ORPHAN_TREE)
  call(fake, "bash", "ok")
  local value, reason = run_input(fake, "bash", V2_WRITE)
  eq(value, V2_WRITE, "value")
  eq(reason, nil, "reason")
end)

case("writes into the module are refused after two notes", function()
  local fake = load_with(ORPHAN_TREE)
  ignore_two_notes(fake)
  local value, reason = run_input(fake, "bash", V2_WRITE)
  eq(value, nil, "value")
  assert(reason:find("^crate_guard: This call was not run%. `cargo check` does not compile "
    .. "backhand/src/v2/"), reason)
  assert(reason:find("Add `mod v2;` to backhand/src/lib.rs before you write more code"), reason)
end)

case("edit tools are refused by path, relative or absolute", function()
  local fake = load_with(ORPHAN_TREE)
  ignore_two_notes(fake)
  for _, path in ipairs({ "backhand/src/v2/inode.rs", "/repo/backhand/src/v2/filesystem/node.rs" }) do
    local value = run_input(fake, "write", { path = path, content = "" })
    eq(value, nil, path)
  end
end)

case("calls outside the module are run after two notes", function()
  local fake = load_with(ORPHAN_TREE)
  ignore_two_notes(fake)
  local inputs = {
    { "bash", { command = "cargo check -p backhand" } },
    { "bash", { command = "echo 'pub mod v2;' >> backhand/src/lib.rs && ls backhand/src/v2/" } },
    { "edit", { path = "backhand/src/lib.rs", old_string = "a", new_string = "b" } },
    { "write", { path = "backhand/src/v3/x.rs", content = "" } },
    { "write", { path = "backhand/src/v22/x.rs", content = "" } },
    { "read", { path = "backhand/src/v2/data.rs" } },
  }
  for _, pair in ipairs(inputs) do
    local value, reason = run_input(fake, pair[1], pair[2])
    eq(value, pair[2], pair[1] .. " value")
    eq(reason, nil, pair[1] .. " reason")
  end
end)

case("a single-file module is refused only for that file", function()
  local fake = load_with({
    ["/repo/Cargo.toml"] = "[package]",
    ["/repo/src/lib.rs"] = "",
    ["/repo/src/extra.rs"] = "",
  })
  ignore_two_notes(fake)
  eq(run_input(fake, "write", { path = "src/extra.rs" }), nil, "extra.rs")
  local input = { path = "src/my_extra.rs" }
  eq(run_input(fake, "write", input), input, "my_extra.rs")
end)

case("the refusal ends when the mod line is added", function()
  local tree = {}
  for path, text in pairs(ORPHAN_TREE) do
    tree[path] = text
  end
  local fake = load_with(tree)
  ignore_two_notes(fake)
  eq(run_input(fake, "bash", V2_WRITE), nil, "before")
  tree["/repo/backhand/src/lib.rs"] = "pub mod v3;\npub mod v2;"
  eq(call(fake, "bash", "ok").text, "ok", "no note after the fix")
  eq(run_input(fake, "bash", V2_WRITE), V2_WRITE, "after")
end)

case("calls from plugins and other sessions are not refused", function()
  local fake = load_with(ORPHAN_TREE)
  ignore_two_notes(fake)
  eq(run_input(fake, "bash", V2_WRITE, { origin = "plugin" }), V2_WRITE, "plugin")
  eq(run_input(fake, "bash", V2_WRITE, { session_id = "other" }), V2_WRITE, "other session")
end)

th.finish()
