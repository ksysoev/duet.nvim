---@brief The `get_context` MCP tool: the agent reads what the user is looking at in the editor,
--- through the context providers of |duet-context|: the code window's file and cursor, the
--- selection (the last one when visual mode has ended) and its diagnostics. See |duet-tools|.

local M = {}

-- What a call without `include` returns.
M.DEFAULT_INCLUDE = { "this", "selection", "diagnostics" }

-- Built-in providers that need no code window. Every other one (a user's too) is about the
-- code window's buffer: without a code window it says so instead of running on the terminal
-- (or other) buffer.
local NO_FILE = { buffers = true, quickfix = true, diagnostics_all = true }

---The providers to run: `include` checked against the known names.
---@param include any
---@return string[]|nil names
---@return string|nil err
local function names_of(include)
  if require("duet.tools.common").arg(include) == nil then
    return M.DEFAULT_INCLUDE
  end
  if type(include) ~= "table" or not vim.islist(include) or #include == 0 then
    return nil, "get_context: include must be a non-empty list of names"
  end
  local context = require("duet.context")
  local known = context.names()
  for _, name in ipairs(include) do
    if not vim.tbl_contains(known, name) then
      return nil, ("get_context: unknown include '%s' (known: %s)"):format(tostring(name), table.concat(known, ", "))
    end
  end
  return include
end

---One section of the result: `name: text`, with block text on lines of its own. A result's
---`detail`, when it has one, stands for its text.
---@param name string
---@param result duet.ContextResult|nil
---@param err string|nil
---@return string
local function section(name, result, err)
  if err then
    return ("%s: (failed: %s)"):format(name, (err:gsub("^context: ", "")))
  elseif not result then
    return ("%s: (none)"):format(name)
  elseif type(result.detail) == "string" and vim.trim(result.detail) ~= "" then
    if result.detail:find("\n", 1, true) then
      return ("%s:\n%s"):format(name, result.detail)
    end
    return ("%s: %s"):format(name, result.detail)
  elseif result.block or result.text:find("\n", 1, true) then
    return ("%s:\n%s"):format(name, result.text)
  end
  return ("%s: %s"):format(name, result.text)
end

---The sections of `names`, separated by blank lines: what `get_context` gives for them. The
---code window is the one |duet.context.editor()| takes. `selection` is the live selection
---when the code window is in visual mode, else the last one made in its buffer
---(|duet.context.last_selection()|); the other providers see the live selection only, so
---`this` is the cursor line once visual mode has ended. References are in duet's own
---`path:L10-L20` format, relative to `root`. Without a code window in the tab (and no file
---hidden under a document that took its place, which they are about then),
---file, this, selection and diagnostics say "(no file is open in the editor)" and the
---others run as usual; when only those were asked for, the result is that message alone.
---@param names string[] known provider names (duet.context.names())
---@param root string the session's root, for references
---@return string
function M.render(names, root)
  local context = require("duet.context")
  local state = context.editor()
  local has_file = state.hidden == true or require("duet.util").is_code_window(state.win)
  if not has_file then
    local any_other = vim.iter(names):any(function(name)
      return NO_FILE[name]
    end)
    if not any_other then
      return "No file is open in the editor."
    end
  end
  ---@type duet.Context
  local ctx = {
    buf = state.buf,
    win = state.win,
    cursor = state.cursor,
    hidden = state.hidden,
    cwd = root,
    range = state.range,
  }
  local with_last = vim.tbl_extend("force", ctx, { range = state.range or context.last_selection(state.buf) })
  local sections = {}
  for _, name in ipairs(names) do
    if not has_file and not NO_FILE[name] then
      sections[#sections + 1] = ("%s: (no file is open in the editor)"):format(name)
    else
      sections[#sections + 1] = section(name, context.get(name, name == "selection" and with_last or ctx))
    end
  end
  return table.concat(sections, "\n\n")
end

---Run `get_context`: one section per name in `include`, as M.render() gives them, references
---relative to the session's root.
---@param args table `{ include? }`
---@param req duet.broker.Request
---@return string|nil text
---@return string|nil err
function M.call(args, req)
  local common = require("duet.tools.common")
  local names, err = names_of((common.arg(args) or {}).include)
  if not names then
    return nil, err
  end
  local root = common.session(req, "fallback", "get_context")
  return M.render(names, root)
end

return M
