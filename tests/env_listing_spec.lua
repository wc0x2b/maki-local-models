-- Tests for env_listing. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")

local case = th.case
local eq = th.eq

--- A `list_dir` over a tree of nested tables: a table is a directory and
--- `true` is a file. A path that is not a directory gives nil.
local function lister(tree)
  return function(rel)
    local node = tree
    for part in rel:gmatch("[^/]+") do
      node = type(node) == "table" and node[part] or nil
    end
    if type(node) ~= "table" then
      return nil
    end
    local out = {}
    for name, child in pairs(node) do
      out[#out + 1] = { name, type(child) == "table" and "directory" or "file" }
    end
    return out
  end
end

local function lines_of(text)
  local out = {}
  for line in text:gmatch("[^\n]+") do
    out[#out + 1] = line
  end
  return out
end

--- Installs a fake maki with `uv.cwd` and `fs.dir` over `tree`, loads the
--- plugin, and gives the fake.
local function load_with(cwd, tree)
  local fake = th.fake_maki()
  local list = lister(tree)
  maki.uv = { cwd = function() return cwd end }
  maki.fs = {
    dir = function(path, opts)
      eq(opts.depth, 1, "depth")
      local rel = path == cwd and "" or path:sub(#cwd + 2)
      return list(rel)
    end,
  }
  package.loaded["env_listing"] = nil
  require("env_listing")
  return fake
end

local plugin = require("env_listing")

case("render lists the tree breadth first, sorted, with / after directories", function()
  local text = plugin.render(lister({
    ["b.c"] = true,
    src = { ["main.rs"] = true, v4 = { ["a.rs"] = true } },
    ["a.h"] = true,
  }))
  local lines = lines_of(text)
  eq(lines[1], "# Files in the working directory", "title")
  eq(lines[3], "./: a.h b.c src/", "root")
  eq(lines[4], "src/: main.rs v4/", "level 2")
  eq(lines[5], "src/v4/: a.rs", "level 3")
  eq(#lines, 5, "line count")
end)

case("render leaves out hidden names and does not open build directories", function()
  local text = plugin.render(lister({
    [".git"] = { HEAD = true },
    [".env"] = true,
    target = { debug = { x = true } },
    node_modules = { left = true },
    __pycache__ = { ["m.pyc"] = true },
    ["Cargo.toml"] = true,
  }))
  eq(text:find(".git", 1, true), nil, "no .git")
  eq(text:find(".env", 1, true), nil, "no .env")
  eq(text:find("debug", 1, true), nil, "target not opened")
  eq(text:find("left", 1, true), nil, "node_modules not opened")
  eq(lines_of(text)[3], "./: Cargo.toml __pycache__/ node_modules/ target/", "root")
end)

case("render names the directories that pass the name limit", function()
  local big = {}
  for i = 1, 10 do
    big[string.format("f%02d.c", i)] = true
  end
  local text = plugin.render(lister({ a = { x = true }, big = big }), 5)
  local lines = lines_of(text)
  eq(lines[3], "./: a/ big/", "root")
  eq(lines[4], "a/: x", "small directory listed")
  eq(lines[5], "These directories are not listed, because the list has a limit: big/ (10 entries).", "note")
end)

case("render stops at the directory limit", function()
  local text = plugin.render(lister({ a = { x = true }, b = { y = true } }), 100, 2)
  local lines = lines_of(text)
  eq(lines[4], "a/: x", "first directory")
  eq(lines[5], "These directories are not listed, because the list has a limit: b/ (1 entries).", "note")
end)

case("render caps the note at 20 directories", function()
  local tree = {}
  for i = 1, 25 do
    tree[string.format("d%02d", i)] = { x = true, y = true }
  end
  local text = plugin.render(lister(tree), 26)
  local note = lines_of(text)[4]
  eq(note:find("d20/", 1, true) ~= nil, true, "20th named")
  eq(note:find("d21/", 1, true), nil, "21st not named")
  eq(note:sub(-13), ", and 5 more.", "count of the rest")
end)

case("render gives nil for an empty or unreadable working directory", function()
  eq(plugin.render(lister({})), nil, "empty")
  eq(plugin.render(function() return nil end), nil, "unreadable")
  eq(plugin.render(lister({ [".git"] = {} })), nil, "only hidden names")
  eq(plugin.render(function() return "error" end), nil, "wrong type")
end)

case("render skips a subdirectory that cannot be read", function()
  local list = lister({ a = { x = true }, b = { y = true } })
  local text = plugin.render(function(rel)
    if rel == "a" then
      return nil
    end
    return list(rel)
  end)
  local lines = lines_of(text)
  eq(lines[4], "b/: y", "readable directory")
  eq(#lines, 4, "no line for the other")
end)

case("loading adds the list to the system prompt", function()
  local fake = load_with("/w", { src = { ["lib.rs"] = true }, ["Cargo.toml"] = true })
  eq(#fake.hints, 1, "one hint")
  local hint = fake.hints[1]
  eq(hint.slot, "after_instructions", "slot")
  eq(hint.prompt, "system", "prompt")
  eq(hint.content:find("src/: lib.rs", 1, true) ~= nil, true, "content")
end)

case("loading adds nothing with no cwd or an empty one", function()
  eq(#load_with(nil, { a = true }).hints, 0, "no cwd")
  eq(#load_with("/w", {}).hints, 0, "empty cwd")
end)

-- Property test: on random trees, the list keeps to its limits, a directory
-- is listed only after its parent, and each line is sorted.
case("render keeps its limits on random trees", function()
  math.randomseed(20261221)
  local function random_tree(depth)
    local node = {}
    for i = 1, math.random(0, 8) do
      local name = (math.random() < 0.1 and "." or "") .. "n" .. i
      if depth < 5 and math.random() < 0.4 then
        node[name] = random_tree(depth + 1)
      else
        node[name] = true
      end
    end
    return node
  end
  for _ = 1, 300 do
    local max_names, max_dirs = math.random(1, 60), math.random(1, 20)
    local text = plugin.render(lister(random_tree(1)), max_names, max_dirs)
    if text then
      local listed, names, dirs = {}, 0, 0
      for _, line in ipairs(lines_of(text)) do
        local dir, rest = line:match("^(.-)/: (.*)$")
        if dir then
          dirs = dirs + 1
          if dir ~= "." then
            local parent = dir:match("^(.*)/[^/]+$") or "."
            eq(listed[parent], true, "parent of " .. dir .. " listed first")
          end
          listed[dir] = true
          local prev = ""
          for word in rest:gmatch("%S+") do
            names = names + 1
            eq(word:sub(1, 1) ~= ".", true, "no hidden name")
            local name = word:gsub("/$", "")
            eq(prev < name, true, "sorted")
            prev = name
          end
        end
      end
      eq(names <= max_names, true, "name limit")
      eq(dirs <= max_dirs, true, "directory limit")
    end
  end
end)

th.finish()
