-- Tests for index_outline. Run with `just quick-test` from the repo root.

package.path = (arg[0]:match("(.*/)") or "./") .. "?.lua;" .. package.path

local th = require("helper")
local policy = require("index_outline.policy")

local case = th.case
local eq = th.eq

local function lines(n)
  return string.rep("x\n", n)
end

-- policy -------------------------------------------------------------------

case("count_lines counts a last line with no newline", function()
  eq(policy.count_lines(""), 0, "empty")
  eq(policy.count_lines("a"), 1, "one line, no newline")
  eq(policy.count_lines("a\n"), 1, "one line")
  eq(policy.count_lines("a\nb"), 2, "two lines, no newline")
  eq(policy.count_lines("\n\n"), 2, "two empty lines")
end)

case("only large source files get an outline", function()
  local p = policy.new()
  local min = policy.MIN_LINES
  local cases = {
    { "/r/src/lib.rs", min, true },
    { "/r/unsquash-2.c", min, true },
    { "/r/squashfs_fs.h", min, true },
    { "/r/src/lib.rs", min - 1, false },
    { "/r/main.py", min, true },
    { "/r/app.tsx", min, true },
    { "/r/server.go", min, true },
    { "/r/core.hpp", min, true },
    { "/r/data.json", min, false },
    { "/r/notes.md", min, false },
    { "/r/config.yaml", min, false },
    { "/r/Makefile", min, false },
    { "/r/archive.tar.rs.bak", min, false },
    { "/r/a.RS", min, false },
  }
  for _, c in ipairs(cases) do
    eq(p:wants(c[1], c[2]), c[3], c[1] .. " with " .. c[2] .. " lines")
  end
end)

case("wants rejects input of the wrong type", function()
  local p = policy.new()
  eq(p:wants(nil, 500), false, "no path")
  eq(p:wants("/r/a.rs", nil), false, "no line count")
  eq(p:wants({}, 500), false, "path is a table")
end)

case("a file gets one outline until an edit or a compaction", function()
  local p = policy.new()
  p:mark("/r/a.rs")
  eq(p:wants("/r/a.rs", 500), false, "after mark")
  eq(p:wants("/r/b.rs", 500), true, "other file")
  p:forget("/r/a.rs")
  eq(p:wants("/r/a.rs", 500), true, "after forget")
  p:mark("/r/a.rs")
  p:mark("/r/b.rs")
  p:forget_all()
  eq(p:wants("/r/a.rs", 500), true, "a after forget_all")
  eq(p:wants("/r/b.rs", 500), true, "b after forget_all")
end)

case("note names the file and keeps the outline", function()
  local text = policy.note("/r/a.rs", 900, "fns:\n  main() [1-3]\n\n")
  assert(text:find("/r/a.rs has 900 lines", 1, true), text)
  eq(text:sub(-#"fns:\n  main() [1-3]"), "fns:\n  main() [1-3]", "end of note")
end)

case("note cuts a long outline", function()
  local outline = string.rep("a", policy.MAX_OUTLINE_CHARS + 500)
  local text = policy.note("/r/a.rs", 900, outline)
  assert(text:find(policy.CUT_TEXT, 1, true), "no cut text")
  assert(not text:find(string.rep("a", policy.MAX_OUTLINE_CHARS + 1), 1, true), "outline not cut")
end)

-- plugin -------------------------------------------------------------------

local OUTLINE = "fns:\n  read_inode(n) [170-351]"

--- Loads index_outline with a fake file system and a fake `maki index` job.
local function load_with(files, job)
  package.loaded["index_runner"] = nil
  local fake = th.load_plugin("index_outline")
  fake.jobs = {}
  fake.mtimes = {}
  job = job or { lines = { "fns:", "  read_inode(n) [170-351]" }, exit_code = 0 }
  maki.fs = {
    read = function(path)
      return files[path]
    end,
    metadata = function(path)
      if path ~= "/proc/self/exe" and not files[path] then
        return nil
      end
      return { is_file = true, mtime = fake.mtimes[path] or 1 }
    end,
  }
  maki.fn = {
    jobstart = function(argv, opts)
      fake.jobs[#fake.jobs + 1] = argv
      if job.start_error then
        return nil, job.start_error
      end
      for _, line in ipairs(job.lines) do
        opts.on_stdout(1, line, "stdout", #line)
      end
      return 1
    end,
    jobwait = function()
      if job.wait_error then
        return nil, job.wait_error
      end
      return { exit_code = job.exit_code }
    end,
  }
  return fake
end

local BIG = "/r/unsquash-2.c"
local FILES = { [BIG] = lines(700), ["/r/small.c"] = lines(20), ["/r/big.json"] = lines(700) }

local function call(fake, tool, input, ctx)
  ctx = ctx or {}
  ctx.tool = tool
  ctx.input = input
  ctx.origin = ctx.origin or "model"
  ctx.session_id = ctx.session_id or "s1"
  return fake.slots["tool.*.output"](th.passthrough, { text = "content" }, ctx)
end

case("the first read of a large C file gets the outline", function()
  local fake = load_with(FILES)
  local out = call(fake, "read", { path = BIG, offset = 1, limit = 50 })
  local head = "content\n\nindex_outline: " .. BIG .. " has 700 lines"
  eq(out.text:sub(1, #head), head, "start of result")
  assert(out.text:find(OUTLINE, 1, true), out.text)
  eq(fake.jobs[1][2], "index", "subcommand")
  eq(fake.jobs[1][3], BIG, "path")
end)

case("the second read of the same file gets no outline", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG })
  eq(call(fake, "read", { path = BIG }).text, "content", "second read")
  eq(#fake.jobs, 1, "index runs")
end)

case("sessions have their own outlines", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG }, { session_id = "s1" })
  local out = call(fake, "read", { path = BIG }, { session_id = "s2" })
  assert(out.text:find("index_outline", 1, true), "s2 got no outline")
end)

case("small files and other languages get no outline", function()
  local fake = load_with(FILES)
  eq(call(fake, "read", { path = "/r/small.c" }).text, "content", "small file")
  eq(call(fake, "read", { path = "/r/big.json" }).text, "content", "data file")
  eq(#fake.jobs, 0, "index runs")
end)

case("an index call by the model counts as the outline", function()
  local fake = load_with(FILES)
  call(fake, "index", { path = BIG })
  eq(call(fake, "read", { path = BIG }).text, "content", "read after index")
end)

case("an edit gives the next read a new outline", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG })
  call(fake, "edit", { path = BIG })
  fake.mtimes[BIG] = 2
  assert(call(fake, "read", { path = BIG }).text:find("index_outline", 1, true), "no new outline")
  eq(#fake.jobs, 2, "index runs")
end)

case("a compaction gives the next read a new outline", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG })
  fake.autocmds.CompactionDone({ data = { session_id = "s1" } })
  assert(call(fake, "read", { path = BIG }).text:find("index_outline", 1, true), "no new outline")
end)

case("calls that are not from the model, errors and receipts are left alone", function()
  local fake = load_with(FILES)
  eq(call(fake, "read", { path = BIG }, { origin = "batch" }).text, "content", "batch call")
  eq(call(fake, "read", { path = BIG }, { receipt = "r1" }).text, "content", "receipt")
  local err = fake.slots["tool.*.output"](th.passthrough, { text = "boom", is_error = true },
    { tool = "read", input = { path = BIG }, origin = "model", session_id = "s1" })
  eq(err.text, "boom", "error result")
  eq(#fake.jobs, 0, "index runs")
end)

case("a read with no path or a missing file is left alone", function()
  local fake = load_with(FILES)
  eq(call(fake, "read", {}).text, "content", "no path")
  eq(call(fake, "read", "not a table").text, "content", "input not a table")
  eq(call(fake, "read", { path = "/r/gone.rs" }).text, "content", "missing file")
end)

case("a failed index run leaves the result alone and tries again later", function()
  local failures = {
    { start_error = "no such file" },
    { wait_error = "jobwait: timed out", lines = {} },
    { exit_code = 1, lines = { "error" } },
    { exit_code = 0, lines = {} },
  }
  for i, job in ipairs(failures) do
    local fake = load_with(FILES, job)
    eq(call(fake, "read", { path = BIG }).text, "content", "failure " .. i)
    eq(#fake.warnings, 1, "warnings for failure " .. i)
    call(fake, "read", { path = BIG })
    eq(#fake.jobs, 2, "index runs for failure " .. i)
  end
end)

case("the session state goes at SessionEnd", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG })
  fake.autocmds.SessionEnd({ data = { session_id = "s1" } })
  assert(call(fake, "read", { path = BIG }).text:find("index_outline", 1, true), "no outline")
end)

case("an outline comes from the cache until the file changes", function()
  local fake = load_with(FILES)
  call(fake, "read", { path = BIG })
  fake.autocmds.CompactionDone({ data = { session_id = "s1" } })
  call(fake, "read", { path = BIG })
  eq(#fake.jobs, 1, "index runs with the same mtime")
  fake.mtimes[BIG] = 2
  fake.autocmds.CompactionDone({ data = { session_id = "s1" } })
  call(fake, "read", { path = BIG })
  eq(#fake.jobs, 2, "index runs after a change")
end)

case("setup rejects an unknown trigger", function()
  local plugin = require("index_outline")
  local ok, err = pcall(plugin.setup, { trigger = "always" })
  eq(ok, false, "setup with a bad trigger")
  assert(tostring(err):find("first_read or no_offset", 1, true), tostring(err))
end)

local function load_no_offset(files)
  local fake = load_with(files)
  package.loaded["index_outline"].setup({ trigger = "no_offset" })
  return fake
end

case("with no_offset, a read from line 1 gets the outline first", function()
  local inputs = { { path = BIG }, { path = BIG, offset = 1 }, { path = BIG, offset = "1" } }
  for i, input in ipairs(inputs) do
    local fake = load_no_offset(FILES)
    local out = call(fake, "read", input)
    local head = "index_outline: " .. BIG .. " has 700 lines"
    eq(out.text:sub(1, #head), head, "start of result " .. i)
    eq(out.text:sub(-#"\n\ncontent"), "\n\ncontent", "end of result " .. i)
  end
end)

case("with no_offset, a read with an offset gets no outline, and a later read from line 1 does", function()
  local fake = load_no_offset(FILES)
  eq(call(fake, "read", { path = BIG, offset = 300, limit = 20 }).text, "content", "read with offset")
  assert(call(fake, "read", { path = BIG }).text:find("index_outline", 1, true), "no outline")
end)

th.finish()
