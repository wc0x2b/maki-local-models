-- The pure part of path_expand: find the words of a message that can be
-- paths, and write the note about the paths that exist.

local M = {}

-- How many words that can be paths the plugin looks up in one message.
M.MAX_CANDIDATES = 20

-- How many paths that exist get a note.
M.MAX_PATHS = 3

-- The longest note, in characters. About 600 tokens.
M.MAX_CHARS = 2500

-- How many entries of a directory the note lists.
M.MAX_DIR_ENTRIES = 40

-- Characters at the end of a word that are punctuation of the sentence, not
-- part of the path.
local TRAILING = "[%.,;:!%?%)%]'\"]+$"

local HEADER = "\n\n[path_expand] Facts about the paths in this message:"

--- True for a word that can be a path: it has a "/" or a file extension,
--- and a letter. "3.14", "//host" and "e.g" are left out or fail the lookup.
local function looks_like_path(word)
  if not word:find("%a") or word:sub(1, 2) == "//" then
    return false
  end
  return word:find("/", 1, true) ~= nil or word:find("%.[%a][%w]*$") ~= nil
end

--- The words of `text` that can be paths, in order, with no repeats, at
--- most MAX_CANDIDATES.
function M.candidates(text)
  local out, seen = {}, {}
  if type(text) ~= "string" then
    return out
  end
  for word in text:gmatch("[%w%._%-/~]+") do
    word = word:gsub(TRAILING, "")
    if word ~= "" and not seen[word] and looks_like_path(word) then
      seen[word] = true
      out[#out + 1] = word
      if #out >= M.MAX_CANDIDATES then
        break
      end
    end
  end
  return out
end

--- A size in bytes as short text.
function M.size_text(bytes)
  if bytes < 1024 then
    return string.format("%d bytes", bytes)
  end
  return string.format("%.1f KB", bytes / 1024)
end

local function indent(text)
  return "  " .. text:gsub("\n", "\n  ")
end

--- The note for one path. `item` is
--- `{ path, kind = "file", lines, bytes, outline? }` or
--- `{ path, kind = "directory", entries = { "a.c", "src/", ... } }`.
function M.describe(item, with_outline)
  if item.kind == "directory" then
    local shown = {}
    for i = 1, math.min(#item.entries, M.MAX_DIR_ENTRIES) do
      shown[i] = item.entries[i]
    end
    local more = #item.entries - #shown
    return string.format("- %s: directory, %d entries: %s%s", item.path, #item.entries,
      table.concat(shown, " "), more > 0 and string.format(" (and %d more)", more) or "")
  end
  local text = string.format("- %s: file, %d lines, %s.", item.path, item.lines, M.size_text(item.bytes))
  if with_outline and item.outline then
    text = text .. "\n  Outline:\n" .. indent(item.outline)
  end
  return text
end

local function joined(items, outlines)
  local parts = { HEADER }
  for i, item in ipairs(items) do
    parts[#parts + 1] = M.describe(item, outlines[i])
  end
  return table.concat(parts, "\n")
end

--- The note for `items`, at most `max_chars` long, or nil for no items.
--- When the note is too long, the outlines go first, from the last item
--- back, and then the end of the text is cut.
function M.render(items, max_chars)
  max_chars = max_chars or M.MAX_CHARS
  if #items == 0 then
    return nil
  end
  local outlines = {}
  for i = 1, #items do
    outlines[i] = true
  end
  local text = joined(items, outlines)
  for i = #items, 1, -1 do
    if #text <= max_chars then
      break
    end
    if items[i].outline then
      outlines[i] = false
      text = joined(items, outlines)
    end
  end
  if #text > max_chars then
    local cut = " (cut)"
    text = text:sub(1, max_chars - #cut) .. cut
  end
  return text
end

return M
