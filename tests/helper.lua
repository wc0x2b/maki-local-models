-- A small test runner, so that specs run on plain LuaJIT with no packages.

local here = arg[0]:match("(.*/)") or "./"
package.path = here .. "../lua/?.lua;" .. here .. "?.lua;" .. package.path

local M = {}

local failures = 0
local passes = 0

function M.case(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passes = passes + 1
  else
    failures = failures + 1
    io.stderr:write("FAIL " .. name .. ": " .. tostring(err) .. "\n")
  end
end

function M.eq(actual, expected, what)
  if actual ~= expected then
    error(string.format("%s: expected %s, got %s", what or "value",
      tostring(expected), tostring(actual)), 2)
  end
end

--- Installs a fake `maki` global that records tools, slots, autocmds and warnings.
function M.fake_maki()
  local fake = { slots = {}, autocmds = {}, warnings = {}, infos = {}, notifications = {}, tools = {},
    compactions = {}, compact_error = nil, layers = {}, hints = {} }
  _G.maki = {
    api = {
      register_tool = function(spec)
        fake.tools[spec.name] = spec
      end,
      set_slot = function(name, layer)
        fake.slots[name] = layer
        fake.layers[name] = fake.layers[name] or {}
        table.insert(fake.layers[name], layer)
      end,
      create_autocmd = function(event, opts)
        fake.autocmds[event] = opts.callback
      end,
      register_prompt_hint = function(hint)
        fake.hints[#fake.hints + 1] = hint
      end,
    },
    -- No cwd, so env_listing adds no file list unless a spec gives one.
    uv = {
      cwd = function()
        return nil
      end,
    },
    log = {
      info = function(text)
        fake.infos[#fake.infos + 1] = text
      end,
      warn = function(text)
        fake.warnings[#fake.warnings + 1] = text
      end,
    },
    session = {
      notify = function(text, opts)
        fake.notifications[#fake.notifications + 1] = { text = text, opts = opts }
        return true
      end,
      request_compact = function(opts)
        if fake.compact_error then
          return nil, fake.compact_error
        end
        fake.compactions[#fake.compactions + 1] = opts
        return true
      end,
    },
  }
  return fake
end

--- Loads a plugin again with a new fake `maki` global.
function M.load_plugin(name)
  local fake = M.fake_maki()
  package.loaded[name] = nil
  require(name)
  return fake
end

function M.passthrough(value)
  return value
end

function M.finish()
  print(string.format("%s: %d passed, %d failed", arg[0], passes, failures))
  os.exit(failures == 0 and 0 or 1)
end

return M
