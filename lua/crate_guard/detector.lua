-- Finds Rust files that no `mod` line reaches from a crate root.
--
-- `cargo check` compiles only the files that the crate root reaches through
-- `mod` lines. A small model can write a whole new module and never add its
-- `mod` line. Then `cargo check` passes and shows no errors for the new code.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

local ROOT_FILES = { "lib.rs", "main.rs" }
local MOD_RS_NAMES = { ["lib.rs"] = true, ["main.rs"] = true, ["mod.rs"] = true }

local function dirname(path)
  return path:match("^(.*)/[^/]*$") or ""
end

local function basename(path)
  return path:match("([^/]*)$")
end

local function join(dir, name)
  if dir == "" then
    return name
  end
  return dir .. "/" .. name
end

--- Removes `.` and `name/..` parts, so that `#[path]` targets match the file list.
local function normalize(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." and #parts > 0 and parts[#parts] ~= ".." then
      parts[#parts] = nil
    elseif part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return table.concat(parts, "/")
end

local function strip_comment(line)
  return (line:gsub("//.*$", ""))
end

--- Removes the attributes and the visibility in front of an item.
local function strip_prefix(line)
  local rest = line
  repeat
    local before = rest
    rest = rest:gsub("^%s*#%b[]", "")
  until rest == before
  rest = rest:gsub("^%s*pub%s*%b()", "")
  rest = rest:gsub("^%s*pub%s+", "")
  return rest
end

--- The `mod name;` lines in `text`. Each entry is `{ name, path }`, where
--- `path` is the value of a `#[path]` attribute on the item, or nil.
--- Inline modules (`mod name { ... }`) have no file, so they are not given.
function M.mod_lines(text)
  local found = {}
  local path_attr = nil
  for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
    local line = strip_comment(raw)
    local attr_path = line:match('#%[%s*path%s*=%s*"([^"]+)"%s*%]')
    if attr_path then
      path_attr = attr_path
    end
    local name = strip_prefix(line):match("^%s*mod%s+([%a_][%w_]*)%s*;")
    if name then
      found[#found + 1] = { name = name, path = path_attr }
      path_attr = nil
    elseif not line:match("^%s*#") and line:match("%S") then
      path_attr = nil
    end
  end
  return found
end

--- The directory that holds the files of the child modules of `file`.
local function child_dir(file)
  local name = basename(file)
  if MOD_RS_NAMES[name] then
    return dirname(file)
  end
  return join(dirname(file), (name:gsub("%.rs$", "")))
end

local function roots_of(present)
  local roots = {}
  for _, name in ipairs(ROOT_FILES) do
    if present[name] then
      roots[#roots + 1] = name
    end
  end
  for file in pairs(present) do
    if file:match("^bin/[^/]+%.rs$") or file:match("^bin/[^/]+/main%.rs$") then
      roots[#roots + 1] = file
    end
  end
  table.sort(roots)
  return roots
end

local function reachable(present, roots, read)
  local reached = {}
  local queue = {}
  for _, root in ipairs(roots) do
    reached[root] = true
    queue[#queue + 1] = root
  end
  local next_index = 1
  while next_index <= #queue do
    local file = queue[next_index]
    next_index = next_index + 1
    local text = read(file)
    if text then
      for _, decl in ipairs(M.mod_lines(text)) do
        local candidates
        if decl.path then
          candidates = { normalize(join(dirname(file), decl.path)) }
        else
          local dir = child_dir(file)
          candidates = { join(dir, decl.name .. ".rs"), join(dir, decl.name .. "/mod.rs") }
        end
        for _, candidate in ipairs(candidates) do
          if present[candidate] and not reached[candidate] then
            reached[candidate] = true
            queue[#queue + 1] = candidate
          end
        end
      end
    end
  end
  return reached
end

--- The module names from the crate root to `file`: "a/b/mod.rs" is {a, b}.
local function module_path(file)
  local parts = {}
  for part in file:gmatch("[^/]+") do
    parts[#parts + 1] = part
  end
  local last = parts[#parts]:gsub("%.rs$", "")
  if last == "mod" then
    parts[#parts] = nil
  else
    parts[#parts] = last
  end
  return parts
end

--- The reached file of the module at `prefix`, or nil.
local function module_file(prefix, reached, roots)
  if #prefix == 0 then
    return roots[1]
  end
  local base = table.concat(prefix, "/")
  if reached[base .. ".rs"] then
    return base .. ".rs"
  end
  if reached[base .. "/mod.rs"] then
    return base .. "/mod.rs"
  end
  return nil
end

--- Finds the files under a crate's `src` directory that no `mod` line reaches.
---
--- `files` lists the `.rs` files, relative to `src`. `read(file)` gives the
--- text of a file, or nil. The result has one entry for each missing `mod`
--- line, sorted by `parent` and `name`:
---   parent: the reached file that must have the line, for example "lib.rs"
---   name:   the module name in the line, for example "v2"
---   target: the module's directory ("v2/") or file ("v2.rs")
---   files:  the number of files that the line would add
--- A directory with no crate root gives no entries.
function M.find_missing(files, read)
  local present = {}
  for _, file in ipairs(files) do
    present[file] = true
  end
  local roots = roots_of(present)
  if #roots == 0 then
    return {}
  end
  local reached = reachable(present, roots, read)

  local by_key = {}
  local result = {}
  for _, file in ipairs(files) do
    -- Files under bin/ that are not roots belong to a binary, not the library.
    if not reached[file] and not file:match("^bin/") then
      local path = module_path(file)
      for depth = 1, #path do
        local prefix = { unpack(path, 1, depth) }
        if not module_file(prefix, reached, roots) then
          local parent = module_file({ unpack(path, 1, depth - 1) }, reached, roots)
          local name = path[depth]
          local key = parent .. "\0" .. name
          local entry = by_key[key]
          if not entry then
            local base = table.concat(prefix, "/")
            entry = { parent = parent, name = name, target = base .. ".rs", files = 0 }
            by_key[key] = entry
            result[#result + 1] = entry
          end
          entry.files = entry.files + 1
          -- A module with files under its directory is shown as that directory.
          if file ~= entry.target then
            entry.target = table.concat(prefix, "/") .. "/"
          end
          break
        end
      end
    end
  end
  table.sort(result, function(a, b)
    if a.parent ~= b.parent then
      return a.parent < b.parent
    end
    return a.name < b.name
  end)
  return result
end

return M
