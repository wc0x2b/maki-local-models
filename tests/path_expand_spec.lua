-- Tests for path_expand. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")

local case = th.case
local eq = th.eq

local note = require("path_expand.note")

local function has(text, part)
  return text ~= nil and text:find(part, 1, true) ~= nil
end

local function lines(n)
  local out = {}
  for i = 1, n do
    out[i] = "line " .. i
  end
  return table.concat(out, "\n") .. "\n"
end

-- A fake file tree under CWD: a string is a file, a table is a directory.
local CWD = "/w"
local TREE = {
  ["small.c"] = lines(10),
  ["big.c"] = lines(300),
  src = { ["lib.rs"] = lines(5), v4 = {}, [".hidden"] = "x" },
}

local function node_at(path)
  if path == CWD then
    return TREE
  end
  if path:sub(1, #CWD + 1) ~= CWD .. "/" then
    return nil
  end
  local node = TREE
  for part in path:sub(#CWD + 2):gmatch("[^/]+") do
    if type(node) ~= "table" then
      return nil
    end
    node = node[part]
  end
  return node
end

local function normalize(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return "/" .. table.concat(parts, "/")
end

local outline_calls = {}

--- Loads the plugin with a fake maki over TREE and a fake index_runner.
local function load_plugin()
  local fake = th.fake_maki()
  maki.uv = { cwd = function() return CWD end }
  maki.fs = {
    joinpath = function(a, b) return a .. "/" .. b end,
    normalize = normalize,
    metadata = function(path)
      local node = node_at(path)
      if node == nil then
        return nil
      end
      return { is_file = type(node) == "string", is_dir = type(node) == "table",
               size = type(node) == "string" and #node or 0 }
    end,
    read = function(path)
      local node = node_at(path)
      return type(node) == "string" and node or nil
    end,
    dir = function(path)
      local node = node_at(path)
      if type(node) ~= "table" then
        return nil
      end
      local out = {}
      for name, child in pairs(node) do
        out[#out + 1] = { name, type(child) == "table" and "directory" or "file" }
      end
      return out
    end,
  }
  package.loaded["index_runner"] = {
    outline = function(path)
      outline_calls[#outline_calls + 1] = path
      return "fn one() 1-100\nfn two() 101-300"
    end,
  }
  package.loaded["path_expand"] = nil
  local plugin = require("path_expand")
  return fake, plugin
end

case("candidates finds paths and file names and strips punctuation", function()
  local got = note.candidates("In squashfs-tools/unsquash-2.c, what is in src/v4/? See main.rs.")
  eq(got[1], "squashfs-tools/unsquash-2.c", "path with comma")
  eq(got[2], "src/v4/", "directory")
  eq(got[3], "main.rs", "file name with full stop")
  eq(#got, 3, "count")
end)

case("candidates leaves out numbers, urls and repeats", function()
  local got = note.candidates("Version 3.14 at https://example.com/x and a.c and a.c")
  eq(got[1], "a.c", "only the file name")
  eq(#got, 1, "count")
  eq(#note.candidates(nil), 0, "nil")
  eq(#note.candidates(""), 0, "empty")
end)

case("candidates stops at the limit", function()
  local words = {}
  for i = 1, 50 do
    words[i] = "f" .. i .. ".c"
  end
  eq(#note.candidates(table.concat(words, " ")), note.MAX_CANDIDATES, "limit")
end)

case("size_text gives bytes and KB", function()
  eq(note.size_text(0), "0 bytes", "zero")
  eq(note.size_text(1023), "1023 bytes", "under 1 KB")
  eq(note.size_text(2048), "2.0 KB", "KB")
end)

case("describe writes a file and a directory", function()
  eq(note.describe({ path = "a.c", kind = "file", lines = 12, bytes = 300 }),
    "- a.c: file, 12 lines, 300 bytes.", "file")
  local with = note.describe({ path = "a.c", kind = "file", lines = 12, bytes = 300, outline = "x\ny" }, true)
  eq(with, "- a.c: file, 12 lines, 300 bytes.\n  Outline:\n  x\n  y", "outline indented")
  local entries = {}
  for i = 1, note.MAX_DIR_ENTRIES + 2 do
    entries[i] = "e" .. i
  end
  local dir = note.describe({ path = "d", kind = "directory", entries = entries })
  eq(has(dir, "- d: directory, 42 entries: e1 "), true, "directory head")
  eq(dir:sub(-13), " (and 2 more)", "rest counted")
end)

case("render drops outlines first, from the last item back, then cuts", function()
  local long = string.rep("x", 400)
  local items = {
    { path = "a.c", kind = "file", lines = 1, bytes = 1, outline = long },
    { path = "b.c", kind = "file", lines = 1, bytes = 1, outline = long },
  }
  local text = note.render(items, 600)
  eq(#text <= 600, true, "fits")
  eq(has(text, "- a.c: file, 1 lines, 1 bytes.\n  Outline:"), true, "first outline kept")
  eq(has(text, "- b.c: file, 1 lines, 1 bytes.\n  Outline:"), false, "second outline dropped")
  local cut = note.render(items, 50)
  eq(#cut, 50, "cut to the limit")
  eq(cut:sub(-6), " (cut)", "cut marked")
  eq(note.render({}), nil, "no items")
end)

case("note_for describes files and directories under cwd", function()
  local _, plugin = load_plugin()
  outline_calls = {}
  local text = plugin.note_for("Look at small.c and big.c and src/.", CWD)
  eq(has(text, "- small.c: file, 10 lines,"), true, "small file")
  eq(has(text, "- big.c: file, 300 lines,"), true, "big file")
  eq(has(text, "fn two() 101-300"), true, "outline of the big file")
  eq(#outline_calls, 1, "no outline for the small file")
  eq(has(text, "- src/: directory, 2 entries: lib.rs v4/"), true, "directory without hidden names")
end)

case("note_for ignores paths that are missing or outside cwd", function()
  local _, plugin = load_plugin()
  eq(plugin.note_for("Read missing.c and /etc/passwd and ../w2/x.c and ~/a.c", CWD), nil, "nothing")
  eq(plugin.note_for("small.c", nil), nil, "no cwd")
  eq(has(plugin.note_for("Read /w/small.c", CWD), "- /w/small.c: file"), true, "absolute under cwd")
end)

case("note_for stops at the path limit", function()
  local _, plugin = load_plugin()
  local text = plugin.note_for("small.c big.c src/ src/lib.rs", CWD)
  eq(has(text, "src/lib.rs"), false, "fourth path left out")
end)

case("the layer adds the note to user messages only", function()
  local fake = load_plugin()
  local layer = fake.slots["agent.user_message"]
  local seen
  local prev = function(msg) seen = msg return msg end
  layer(prev, { text = "What is in small.c?", source = "headless" }, {})
  eq(has(seen.text, "What is in small.c?\n\n[path_expand]"), true, "note after the text")
  eq(seen.source, "headless", "other fields kept")
  local plugin_msg = { text = "small.c", source = "plugin" }
  layer(prev, plugin_msg, {})
  eq(seen, plugin_msg, "plugin message left alone")
  local plain = { text = "Hello", source = "tui" }
  layer(prev, plain, {})
  eq(seen, plain, "no path, no change")
  layer(prev, nil, {})
  eq(seen, nil, "nil passed on")
end)

case("the layer passes the message on when a lookup fails", function()
  local fake = load_plugin()
  maki.fs.metadata = function() error("boom") end
  local layer = fake.slots["agent.user_message"]
  local seen
  local msg = { text = "small.c", source = "tui" }
  layer(function(m) seen = m return m end, msg, {})
  eq(seen, msg, "unchanged")
  eq(#fake.warnings, 1, "warned")
end)

-- Property test: on random text, candidates have no repeats and no edge
-- punctuation, and render keeps to its limit.
case("candidates and render keep their rules on random input", function()
  math.randomseed(20261222)
  local alphabet = { "a", "b", "/", ".", ",", " ", "-", "_", "1", ":", "(", ")", "c", "rs" }
  for _ = 1, 500 do
    local parts = {}
    for i = 1, math.random(0, 60) do
      parts[i] = alphabet[math.random(#alphabet)]
    end
    local got = note.candidates(table.concat(parts))
    local seen = {}
    eq(#got <= note.MAX_CANDIDATES, true, "candidate limit")
    for _, word in ipairs(got) do
      eq(seen[word], nil, "no repeat")
      seen[word] = true
      eq(word:find("[%.,;:]$"), nil, "no trailing punctuation")
      eq(word:find("%a") ~= nil, true, "has a letter")
    end
    local items = {}
    for i = 1, math.random(0, 3) do
      items[i] = { path = "p" .. i, kind = "file", lines = i, bytes = i,
                   outline = string.rep("o", math.random(0, 3000)) }
    end
    local limit = math.random(60, 3000)
    local text = note.render(items, limit)
    if #items == 0 then
      eq(text, nil, "nil for no items")
    else
      eq(#text <= limit, true, "render limit")
    end
  end
end)

th.finish()
