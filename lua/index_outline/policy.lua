-- Decides when to add the outline of a source file to a `read` result.
--
-- This module has no dependency on the `maki` global, so plain LuaJIT can
-- run its tests.

local M = {}

-- The code languages of maki's index, from EXT_TO_LANG in its indexer. An
-- outline of a data or doc file (JSON, YAML, TOML, Markdown) helps little,
-- so those are left out. The A/B test measured only Rust and C.
M.SOURCE_EXTENSIONS = {}
for ext in ([[rs py pyi ts tsx js jsx mjs cjs go java c h cpp cc cxx hpp hxx hh ixx cs php sh bash zsh lua]]):gmatch("%S+") do
  M.SOURCE_EXTENSIONS[ext] = true
end

-- A shorter file costs few tokens to read in full, so its outline saves
-- little.
M.MIN_LINES = 150

-- An outline longer than this is cut, so that it cannot fill a small
-- context. The outline of a 5900-line Rust file is about 7600 characters.
M.MAX_OUTLINE_CHARS = 8000

-- When a read of a large file gets the outline.
M.Trigger = {
  -- The first read of each file.
  FIRST_READ = "first_read",
  -- The first read of each file that starts at line 1.
  NO_OFFSET = "no_offset",
}

function M.is_trigger(value)
  return value == M.Trigger.FIRST_READ or value == M.Trigger.NO_OFFSET
end

M.CUT_TEXT = "\n[The outline is cut. Run the index tool to see all of it.]"

local Policy = {}
Policy.__index = Policy

function M.new()
  return setmetatable({ outlined = {} }, Policy)
end

local function extension(path)
  return path:match("%.([%w]+)$")
end

--- Whether a `read` of `path`, a file with `line_count` lines, gets an outline.
function Policy:wants(path, line_count)
  if type(path) ~= "string" or type(line_count) ~= "number" then
    return false
  end
  return M.SOURCE_EXTENSIONS[extension(path)] == true
    and line_count >= M.MIN_LINES
    and not self.outlined[path]
end

--- Records that the model has the outline of `path` in its context, from
--- this plugin or from its own index call.
function Policy:mark(path)
  self.outlined[path] = true
end

--- An edit moves the line ranges of `path`, so its next read gets a new
--- outline.
function Policy:forget(path)
  self.outlined[path] = nil
end

--- A compaction takes the outlines out of the context.
function Policy:forget_all()
  self.outlined = {}
end

--- The text to add after the read result.
function M.note(path, line_count, outline)
  local body = outline:gsub("%s+$", "")
  if #body > M.MAX_OUTLINE_CHARS then
    body = body:sub(1, M.MAX_OUTLINE_CHARS) .. M.CUT_TEXT
  end
  return string.format(
    "\n\nindex_outline: %s has %d lines. This is its outline from the index tool. "
      .. "The numbers in [] are line ranges. Read only the ranges that you need.\n%s",
    path, line_count, body)
end

--- The number of lines in `text`. A last line with no newline counts.
function M.count_lines(text)
  if text == "" then
    return 0
  end
  local _, newlines = text:gsub("\n", "")
  if text:sub(-1) ~= "\n" then
    newlines = newlines + 1
  end
  return newlines
end

return M
