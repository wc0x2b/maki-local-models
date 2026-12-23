-- Tells which tool calls change source code that a build compiles.

local M = {}

local EDIT_TOOLS = { edit = true, write = true, multiedit = true, edit_lines = true, insert_lines = true }

local EXTENSIONS = {}
for ext in ("rs c h cc cpp cxx hh hpp hxx go zig"):gmatch("%S+") do
  EXTENSIONS[ext] = true
end

local BUILD_FILES = {
  ["Cargo.toml"] = true, ["Makefile"] = true, ["makefile"] = true, ["CMakeLists.txt"] = true,
  ["meson.build"] = true, ["justfile"] = true, ["Justfile"] = true, ["go.mod"] = true,
}

local function is_source(path)
  local name = path:match("([^/]+)$") or ""
  return BUILD_FILES[name] == true or EXTENSIONS[name:match("%.([%w]+)$") or ""] == true
end

-- A scratch file in /tmp is not a part of the project.
local function in_project(path, cwd)
  return path:sub(1, 1) ~= "/" or path:sub(1, #cwd + 1) == cwd .. "/"
end

local function counts(path, cwd)
  return is_source(path) and in_project(path, cwd)
end

local function any_path(text, cwd)
  for word in text:gmatch("[%w%._/%-]+") do
    if counts(word, cwd) then
      return true
    end
  end
  return false
end

-- Inkling 2 Mini writes most files with `cat > f <<EOF` or a Python script.
local function bash_writes(command, cwd)
  for target in command:gmatch(">%s*['\"]?([%w%._/%-]+)") do
    if counts(target, cwd) then
      return true
    end
  end
  for args in command:gmatch("%f[%w]tee%s+([^|;&\n]+)") do
    if any_path(args, cwd) then
      return true
    end
  end
  for args in command:gmatch("%f[%w]sed%s+([^|\n]+)") do
    if (" " .. args):match("%s%-%a*i") and any_path(args, cwd) then
      return true
    end
  end
  local by_script = command:match("write_text%(") or command:match("%.write%(")
  if by_script and command:match("%f[%w]python") then
    return any_path(command, cwd)
  end
  return command:match("%f[%w]patch%s+%-") ~= nil or command:match("%f[%w]git%s+apply%s") ~= nil
end

--- True when the call changes source code or a build file under `cwd`.
function M.is_changed_by(tool, input, cwd)
  if type(input) ~= "table" then
    return false
  end
  if EDIT_TOOLS[tool] then
    return type(input.path) == "string" and counts(input.path, cwd)
  end
  return tool == "bash" and type(input.command) == "string" and bash_writes(input.command, cwd)
end

return M
