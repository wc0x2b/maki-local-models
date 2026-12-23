-- Finds the build command in a bash call. The plugin runs that command again
-- later, so this module accepts only a command that it understands, and never
-- the part of the call that writes files.

local M = {}

local function set(words)
  local out = {}
  for word in words:gmatch("%S+") do
    out[word] = true
  end
  return out
end

-- A target with one of these words does more than build, or prints only.
local OTHER_WORK = set("clean distclean install uninstall run start serve deploy publish push release "
  .. "fmt format list help summary flash bench watch reset init")

-- Tools that build only with one of these subcommands.
local SUBCOMMANDS = {
  cargo = set("build b check c test t clippy nextest"),
  go = set("build vet test"),
  zig = set("build test"),
  meson = set("compile test"),
  bazel = set("build test"),
}

local TARGET_RUNNERS = set("just make gmake ninja")
local COMPILERS = set("cc gcc clang c++ g++ clang++")
local SHELLS = set("sh bash")
local PRINT_ONLY = set("--version -V --help -h -n --dry-run --just-print --list -l --show --summary --evaluate")
local SCRIPT_WORDS = { "build", "compile", "check", "test", "make" }

-- Cuts a bash call into its commands. Each entry is { text, piped }, where
-- text stops at the first pipe. Heredoc bodies are left out. Gives nil for a
-- call with an open quote.
local function split(call)
  local commands, buf = {}, {}
  local quote, in_pipe = nil, false
  local heredocs = {}
  local i, n = 1, #call

  local function finish()
    local text = table.concat(buf):match("^%s*(.-)%s*$")
    if text ~= "" then
      commands[#commands + 1] = text
    end
    buf, in_pipe = {}, false
  end
  local function keep(text)
    if not in_pipe then
      buf[#buf + 1] = text
    end
  end

  while i <= n do
    local c = call:sub(i, i)
    if quote then
      keep(c)
      if c == "\\" and quote == '"' then
        i = i + 1
        keep(call:sub(i, i))
      elseif c == quote then
        quote = nil
      end
    elseif c == "\\" then
      if call:sub(i + 1, i + 1) == "\n" then
        keep(" ")
      else
        keep(call:sub(i, i + 1))
      end
      i = i + 1
    elseif c == "'" or c == '"' then
      quote = c
      keep(c)
    elseif c == "#" and (i == 1 or call:sub(i - 1, i - 1):match("%s")) then
      i = (call:find("\n", i, true) or n + 1) - 1
    elseif c == "<" and call:match("^<<%-?%s*['\"]?[%w_]", i) then
      local word, stop = call:match("^<<%-?%s*['\"]?([%w_]+)['\"]?()", i)
      heredocs[#heredocs + 1] = word
      keep("<<")
      i = stop - 1
    elseif c == "\n" then
      finish()
      for _, word in ipairs(heredocs) do
        repeat
          local line, stop = call:match("^([^\n]*)()", i + 1)
          i = stop
          local at_end = line:match("^%s*(.-)%s*$") == word
        until at_end or i > n
      end
      heredocs = {}
    elseif c == ";" then
      finish()
    elseif c == "&" then
      local before, after = call:sub(i - 1, i - 1), call:sub(i + 1, i + 1)
      if after == "&" then
        finish()
        i = i + 1
      elseif before == ">" or after == ">" then
        keep(c)
      else
        -- A command in the background has no result to learn from.
        buf = {}
        finish()
      end
    elseif c == "|" then
      if call:sub(i + 1, i + 1) == "|" then
        finish()
        i = i + 1
      else
        in_pipe = true
      end
    else
      keep(c)
    end
    i = i + 1
  end
  if quote then
    return nil
  end
  finish()
  return commands
end

local function words_of(text)
  local out = {}
  for word in text:gmatch("%S+") do
    out[#out + 1] = word
  end
  return out
end

local function any(words, first, test)
  for i = first, #words do
    if test(words[i]) then
      return true
    end
  end
  return false
end

local function names_other_work(word)
  if word:sub(1, 1) == "-" or word:find("=", 1, true) then
    return false
  end
  for part in word:gmatch("%a+") do
    if OTHER_WORK[part:lower()] then
      return true
    end
  end
  return false
end

local function is_build_script(path)
  local name = path:match("([^/]+)$") or ""
  local stem, ext = name:match("^(.-)%.(%w+)$")
  if ext and ext ~= "sh" and ext ~= "bash" then
    return false
  end
  stem = (stem or name):lower()
  for _, word in ipairs(SCRIPT_WORDS) do
    if stem:find(word, 1, true) then
      return true
    end
  end
  return false
end

-- The place of the program in `words`, after variables and wrappers.
local function program_at(words)
  local i = 1
  while words[i] do
    if words[i]:match("^[%a_][%w_]*=") or words[i] == "env" or words[i] == "time" or words[i] == "rtk" then
      i = i + 1
    elseif words[i] == "timeout" then
      i = i + 1
      while words[i] and words[i]:match("^%-") do
        i = i + 1
      end
      i = i + 1
    else
      return i
    end
  end
  return nil
end

local function is_build(text)
  local words = words_of(text)
  local at = program_at(words)
  if not at then
    return false
  end
  local program, first = words[at], at + 1
  if any(words, first, function(w) return PRINT_ONLY[w] end) then
    return false
  end
  if SUBCOMMANDS[program] then
    if words[first] and words[first]:sub(1, 1) == "+" then
      first = first + 1
    end
    return SUBCOMMANDS[program][words[first] or ""] == true
  end
  if TARGET_RUNNERS[program] then
    return not any(words, first, names_other_work)
  end
  if program == "cmake" then
    return words[first] == "--build" and not any(words, first, function(w) return OTHER_WORK[w] or w == "--install" end)
  end
  if COMPILERS[program] then
    return any(words, first, function(w) return w:match("%.[%a+]+$") ~= nil end)
  end
  if SHELLS[program] and words[first] then
    program, first = words[first], first + 1
  elseif not program:find("/", 1, true) then
    return false
  end
  return is_build_script(program) and not any(words, first, names_other_work)
end

-- Takes away the redirects that only hide or join output.
local function without_output_redirects(text)
  return (text:gsub("%s*%d?>&%d", ""):gsub("%s*&?%d?>%s*/dev/null", ""))
end

--- The last build command in a bash call, as { command, dir }, or nil.
--- `dir` is the directory that a `cd` in the call went to, or nil.
function M.find(call)
  local found, dir = nil, nil
  for _, text in ipairs(split(call) or {}) do
    local target = text:match("^cd%s+([^%s'\"$`~]+)$")
    if target then
      dir = (dir and target:sub(1, 1) ~= "/") and (dir .. "/" .. target) or target
    elseif text:match("^cd%f[%s]") or text:match("^pushd%f[%s]") or text:match("^popd") then
      -- The directory of the commands that follow is not known.
      return found
    else
      local command = without_output_redirects(text)
      if not command:find("[<>`$(){}]") and is_build(command) then
        found = { command = command, dir = dir }
      end
    end
  end
  return found
end

return M
