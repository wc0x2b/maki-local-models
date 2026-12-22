-- Adds a list of the files in the working directory to the system prompt.
--
-- maki's Environment block gives the working directory but not its files. In
-- 393 of 599 nav runs (rounds 21 and 22), Inkling 2 Mini made its first call
-- `ls`, `pwd && ls` or `find . -name <file>`, although each question gave the
-- path of the file. A list in the prompt costs no call.
--
-- The list is breadth first, so that the top of the tree is always in it,
-- and it stops at MAX_NAMES names. maki makes the list once, when it loads
-- the plugin.

-- Enough for the top three or four levels of a mid-size repository, at about
-- 1500 tokens.
local MAX_NAMES = 200

-- A cap on the directories that the plugin reads, for a very wide tree.
local MAX_DIRS = 100

-- How many of the directories that are not listed the note names.
local MAX_NOT_LISTED = 20

-- Directories with build output or packages, which are large and seldom what
-- a task is about. Names that start with "." are also not listed.
local SKIP_DIRS = {
  target = true,
  node_modules = true,
  __pycache__ = true,
}

local unpack = table.unpack or unpack

local M = {}

local function is_listed(name)
  return name:sub(1, 1) ~= "."
end

local function sorted_entries(entries)
  local out = {}
  for _, entry in ipairs(entries) do
    if is_listed(entry[1]) then
      out[#out + 1] = { name = entry[1], is_dir = entry[2] == "directory" }
    end
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

local function join(dir, name)
  if dir == "" then
    return name
  end
  if name == "" then
    return dir
  end
  return dir .. "/" .. name
end

local function dir_entries_or_nil(list_dir, dir)
  local entries = list_dir(dir)
  if type(entries) ~= "table" then
    return nil
  end
  return sorted_entries(entries)
end

--- The text of the list. `list_dir(rel)` gives the entries of a directory,
--- relative to the working directory ("" is the working directory), as
--- `{ {name, type}, ... }` with the types of `maki.fs.dir`, or nil if the
--- directory cannot be read. nil when the working directory has no entries.
function M.render(list_dir, max_names, max_dirs)
  max_names = max_names or MAX_NAMES
  max_dirs = max_dirs or MAX_DIRS
  local lines, queue, head = {}, { "" }, 1
  local names, dirs_read = 0, 0
  local not_listed = {}
  while head <= #queue do
    local dir = queue[head]
    head = head + 1
    local entries = dir_entries_or_nil(list_dir, dir)
    if entries and #entries > 0 then
      if names + #entries > max_names or dirs_read >= max_dirs then
        not_listed[#not_listed + 1] = string.format("%s/ (%d entries)", dir, #entries)
      else
        dirs_read = dirs_read + 1
        names = names + #entries
        local words = {}
        for _, entry in ipairs(entries) do
          if entry.is_dir then
            words[#words + 1] = entry.name .. "/"
            if not SKIP_DIRS[entry.name] then
              queue[#queue + 1] = join(dir, entry.name)
            end
          else
            words[#words + 1] = entry.name
          end
        end
        lines[#lines + 1] = (dir == "" and "." or dir) .. "/: " .. table.concat(words, " ")
      end
    end
  end
  if #lines == 0 then
    return nil
  end
  local text = "# Files in the working directory\n"
    .. "Each line is a directory and its entries. Names that end in / are directories.\n"
    .. table.concat(lines, "\n")
  if #not_listed > 0 then
    local shown = { unpack(not_listed, 1, math.min(#not_listed, MAX_NOT_LISTED)) }
    local more = #not_listed - #shown
    text = text .. "\nThese directories are not listed, because the list has a limit: "
      .. table.concat(shown, ", ")
      .. (more > 0 and string.format(", and %d more", more) or "") .. "."
  end
  return text
end

M.MAX_NAMES = MAX_NAMES

if maki and maki.api then
  local cwd = maki.uv.cwd()
  if cwd then
    local text = M.render(function(rel)
      return (maki.fs.dir(join(cwd, rel), { depth = 1 }))
    end)
    if text then
      maki.api.register_prompt_hint({ slot = "after_instructions", prompt = "system", content = text })
    end
  end
end

return M
