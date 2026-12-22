-- The pure part of check_on_edit: which calls change Rust code, where the
-- crate is, and the note that sums up the `cargo check` output.

local M = {}

-- Tools that write the file named in their `path`.
local EDIT_TOOLS = { edit = true, write = true, multiedit = true, edit_lines = true, insert_lines = true }

-- Errors and warnings that the note shows. The model can run cargo itself
-- for the rest.
M.MAX_LINES = 12
M.MAX_CHARS = 1500

local function is_rust_path(path)
  return type(path) == "string" and (path:match("%.rs$") ~= nil or path:match("Cargo%.toml$") ~= nil)
end

--- True when a bash command can write a Rust source file.
--- Inkling writes most files with `cat > f <<EOF` or a Python script.
local function bash_writes_rust(command)
  if command:match("%f[%w]cargo%s") then
    -- The command builds the crate itself, so its output has the result.
    return false
  end
  local mentions_rust = command:match("%.rs%f[^%w_]") or command:match("Cargo%.toml")
  if not mentions_rust then
    return false
  end
  local clean = command:gsub("%d?>%s*/dev/null", "")
  return clean:match("sed%s+%-i") ~= nil
    or clean:match("%f[%w]tee%s") ~= nil
    or clean:match(">%s*[%w%._/%-]+%.rs") ~= nil
    or clean:match("write_text%(") ~= nil
    or clean:match("%.write%(") ~= nil
    or clean:match("%f[%w]patch%s") ~= nil
end

--- The path that a call writes (or "" for a bash write with no single path),
--- or nil when the call does not change Rust code.
function M.written(tool, input)
  if type(input) ~= "table" then
    return nil
  end
  if EDIT_TOOLS[tool] then
    return is_rust_path(input.path) and input.path or nil
  end
  if tool == "bash" and type(input.command) == "string" and bash_writes_rust(input.command) then
    return ""
  end
  return nil
end

--- The nearest directory at or above `dir` that has a Cargo.toml, and not
--- above `top`. `has_manifest(dir)` tells if `dir` has one.
function M.crate_root(dir, top, has_manifest)
  local d = dir
  while d and #d >= #top do
    if has_manifest(d) then
      return d
    end
    local parent = d:match("^(.*)/[^/]+$")
    if not parent or parent == "" or parent == d then
      break
    end
    d = parent
  end
  return nil
end

--- The note for one `cargo check --message-format short` run.
function M.note(exit_code, lines)
  local errors, warnings = {}, {}
  for _, line in ipairs(lines) do
    if line:match(": error") or line:match("^error%[") then
      errors[#errors + 1] = line
    elseif line:match(": warning") then
      warnings[#warnings + 1] = line
    end
  end
  if exit_code == 0 and #warnings == 0 then
    return "[check_on_edit] cargo check after this change: no errors and no warnings."
  end
  local head
  if exit_code == 0 then
    head = string.format("[check_on_edit] cargo check after this change: no errors, %d warnings:", #warnings)
  else
    head = string.format("[check_on_edit] cargo check after this change: %d errors, %d warnings:",
      #errors, #warnings)
  end
  local shown, chars = {}, #head
  for _, list in ipairs({ errors, warnings }) do
    for _, line in ipairs(list) do
      if #shown >= M.MAX_LINES or chars + #line + 1 > M.MAX_CHARS then
        break
      end
      shown[#shown + 1] = line
      chars = chars + #line + 1
    end
  end
  if exit_code ~= 0 and #errors == 0 then
    -- No line in the short format, for example a broken Cargo.toml: show the end.
    for i = math.max(1, #lines - 4), #lines do
      if #shown < M.MAX_LINES and chars + #lines[i] + 1 <= M.MAX_CHARS then
        shown[#shown + 1] = lines[i]
        chars = chars + #lines[i] + 1
      end
    end
  end
  local hidden = #errors + #warnings - #shown
  local tail = hidden > 0 and string.format("\n(%d more lines; run cargo check to see them all)", hidden) or ""
  return head .. "\n" .. table.concat(shown, "\n") .. tail
end

return M
