-- Adds facts about the paths that a user message names to the end of the
-- message: the size of a file, the outline of a large source file, and the
-- entries of a directory.
--
-- In 393 of 599 nav runs (rounds 21 and 22), Inkling 2 Mini made its first
-- call `ls`, `pwd && ls` or `find . -name <file>` to find a file that the
-- question named. On the structure questions it then read the file to find
-- its functions. The note gives both, and costs no call.
--
-- The layer is on `agent.user_message`, so the model sees the note as part
-- of the message. Messages that plugins send are left alone.

local index_runner = require("index_runner")
local note = require("path_expand.note")

-- A smaller file fits in one read, so its outline saves no call.
local OUTLINE_MIN_LINES = 200

-- A larger file is not read to count its lines.
local MAX_FILE_BYTES = 4 * 1024 * 1024

local LABEL = "path_expand"

local M = {}

local function under(path, cwd)
  return path == cwd or path:sub(1, #cwd + 1) == cwd .. "/"
end

local function count_lines(source)
  local _, newlines = source:gsub("\n", "")
  if source ~= "" and source:sub(-1) ~= "\n" then
    newlines = newlines + 1
  end
  return newlines
end

local function file_item(word, path, meta)
  local item = { path = word, kind = "file", bytes = meta.size or 0, lines = 0 }
  if item.bytes > MAX_FILE_BYTES then
    return nil
  end
  local source = maki.fs.read(path)
  if not source then
    return nil
  end
  item.lines = count_lines(source)
  if item.lines >= OUTLINE_MIN_LINES then
    local outline, err = index_runner.outline(path)
    if outline then
      item.outline = outline
    else
      maki.log.warn(LABEL .. ": no outline for " .. path .. ": " .. tostring(err))
    end
  end
  return item
end

local function directory_item(word, path)
  local entries = maki.fs.dir(path, { depth = 1 })
  if not entries then
    return nil
  end
  local names = {}
  for _, entry in ipairs(entries) do
    if entry[1]:sub(1, 1) ~= "." then
      names[#names + 1] = entry[1] .. (entry[2] == "directory" and "/" or "")
    end
  end
  table.sort(names)
  return { path = word, kind = "directory", entries = names }
end

--- The item for `word`, or nil when it is not a path under `cwd`.
local function lookup(word, cwd)
  local path = word
  if path:sub(1, 2) == "~/" then
    return nil
  end
  if path:sub(1, 1) ~= "/" then
    path = maki.fs.joinpath(cwd, path)
  end
  path = maki.fs.normalize(path)
  if not under(path, cwd) or path == cwd then
    return nil
  end
  local meta = maki.fs.metadata(path)
  if not meta then
    return nil
  end
  if meta.is_file then
    return file_item(word, path, meta)
  end
  if meta.is_dir then
    return directory_item(word, path)
  end
  return nil
end

--- The note for the paths in `text`, or nil.
function M.note_for(text, cwd)
  if not cwd then
    return nil
  end
  local items = {}
  for _, word in ipairs(note.candidates(text)) do
    local item = lookup(word, cwd)
    if item then
      items[#items + 1] = item
      if #items >= note.MAX_PATHS then
        break
      end
    end
  end
  return note.render(items)
end

if maki and maki.api then
  maki.api.set_slot("agent.user_message", function(prev, msg, ctx)
    if type(msg) == "table" and type(msg.text) == "string" and msg.source ~= "plugin" then
      local ok, text = pcall(M.note_for, msg.text, maki.uv.cwd())
      if ok and text then
        local out = {}
        for k, v in pairs(msg) do
          out[k] = v
        end
        out.text = msg.text .. text
        maki.log.info(LABEL .. ": added a note of " .. #text .. " characters")
        return prev(out, ctx)
      elseif not ok then
        maki.log.warn(LABEL .. ": " .. tostring(text))
      end
    end
    return prev(msg, ctx)
  end)
end

return M
