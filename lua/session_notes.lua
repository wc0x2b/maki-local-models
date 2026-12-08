-- Gives each agent a `notes` tool, and keeps its notes through compactions.
-- See session_notes/store.lua.

local store_module = require("session_notes.store")

local store = store_module.new()

-- maki takes the description once, when the tool is registered, so it gives
-- the default limit. A setup with another max_bytes changes the limit in
-- the save text and in the error, but not here.
local DESCRIPTION = "Replace your notes with `text`. Your notes stay when a summary "
  .. "replaces your context, so keep in them the facts that you will need "
  .. "again: struct fields, sizes, file paths, line numbers, and your next "
  .. "step. Each call replaces all the old notes. Keep them short, "
  .. store_module.size_hint(store_module.DEFAULTS.max_bytes)
  .. ", and do not copy code or file text into them."

-- A tool ctx has methods, and a slot ctx has fields.
local function ctx_value(ctx, name)
  local value = ctx[name]
  if type(value) == "function" then
    return value(ctx)
  end
  return value
end

local function owner_of(ctx)
  return store_module.owner(ctx_value(ctx, "session_id"), ctx_value(ctx, "task_id"))
end

local function append(old, new)
  return old and (old .. "\n" .. new) or new
end

maki.api.register_tool({
  name = "notes",
  description = DESCRIPTION,
  schema = {
    type = "object",
    properties = {
      text = { type = "string", description = "All of your notes" },
    },
    required = { "text" },
  },
  permission = {},
  handler = function(input, ctx)
    local text, is_error = store:write(owner_of(ctx), input.text)
    return { llm_output = text, is_error = is_error }
  end,
})

maki.api.set_slot("agent.compact.before", function(prev, value, ctx)
  local result = store:before_compaction(owner_of(ctx), value.reason)
  if result then
    if result.defer then
      value.defer = append(value.defer, result.defer)
    end
    if result.continue then
      value.continue = append(value.continue, result.continue)
    end
  end
  return prev(value, ctx)
end)

maki.api.create_autocmd("TurnComplete", {
  callback = function(ev)
    local data = ev.data
    store:on_turn(store_module.owner(data.session_id, data.id), data.context_size, data.context_window)
  end,
})

maki.api.create_autocmd("SessionEnd", {
  callback = function(ev)
    store:end_session(ev.data.session_id)
  end,
})

local M = {}

--- Sets the options, for example `require("session_notes").setup({ max_bytes = 8192 })`.
function M.setup(opts)
  store = store_module.new(opts)
end

return M
