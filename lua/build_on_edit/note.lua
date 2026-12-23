-- The texts that build_on_edit adds to a tool result.

local M = {}

M.MAX_LINES = 12
M.MAX_CHARS = 1500

local LABEL = "[build_on_edit] "

-- Without these, one long linker line can hide the first error.
local MAX_LINE_CHARS = 300

local PROBLEMS = {
  -- With no colon or bracket, a file name such as error.c in a printed command matches.
  "[Ee]rror:", "error%[", "[Ww]arning:", "undefined reference", "multiple definition", "panicked at",
  "%f[%a]FAIL", "[Aa]ssertion", "%*%*%*",
}

local function is_problem(line)
  for _, pattern in ipairs(PROBLEMS) do
    if line:find(pattern) then
      return true
    end
  end
  return false
end

-- Compilers of the Rust family give the place on the line after the message.
local function is_place(line)
  return line:match("^%s*%-%->%s") ~= nil
end

local function problems(lines)
  local out = {}
  for i, line in ipairs(lines) do
    if is_problem(line) or (is_place(line) and i > 1 and is_problem(lines[i - 1])) then
      out[#out + 1] = line
    end
  end
  return out
end

local function last_lines(lines, count)
  local out = {}
  for i = math.max(1, #lines - count + 1), #lines do
    out[#out + 1] = lines[i]
  end
  return out
end

--- The note for one build: its command, its exit code and its output.
function M.result(command, exit_code, lines)
  local found = problems(lines)
  if exit_code == 0 and #found == 0 then
    return LABEL .. "`" .. command .. "` after this change: passed."
  end
  local state = exit_code == 0 and "passed, with messages" or ("failed with exit code " .. tostring(exit_code))
  local head = LABEL .. "`" .. command .. "` after this change: " .. state .. ":"
  if #found == 0 then
    found = last_lines(lines, M.MAX_LINES)
  end
  local shown, chars = {}, 0
  for _, line in ipairs(found) do
    local text = line:sub(1, MAX_LINE_CHARS)
    if #shown >= M.MAX_LINES or chars + #text + 1 > M.MAX_CHARS then
      break
    end
    shown[#shown + 1] = text
    chars = chars + #text + 1
  end
  local hidden = #found - #shown
  if hidden > 0 then
    shown[#shown + 1] = string.format("(%d more lines; run the command to see them all)", hidden)
  end
  return head .. "\n" .. table.concat(shown, "\n")
end

function M.not_built()
  return LABEL .. "This change is not built yet. Run the build command of this project now. "
    .. "After that, it runs again after each change."
end

function M.too_slow(command, seconds)
  return LABEL .. "`" .. command .. "` did not end in " .. seconds
    .. " seconds, so it does not run after changes. Run it when you need it."
end

return M
