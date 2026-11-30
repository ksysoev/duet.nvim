---@brief The `show` MCP tool: the agent shows the user a document (markdown by default) or a
--- file, read-only, in an editor buffer (see duet.show). Returns at once. See |duet-tools|.

local M = {}

---An argument as given, with JSON null as missing.
---@param value any
---@return any
local function arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

---The root of the session the call comes from (the current tab's project root for an
---unknown session).
---@param req duet.broker.Request
---@return string root
local function session_root(req)
  local terminal = require("duet.terminal")
  local session = req and req.session_id and terminal.get(req.session_id)
  return session and session.root or terminal.root()
end

---Run `show`: show the document (see |duet.show()|).
---@param args table the tool's arguments: title, content or path, filetype, reuse, focus
---@param req duet.broker.Request
---@return string|nil text "shown"
---@return string|nil err
function M.call(args, req)
  args = args or {}
  local buf, err = require("duet.show").show({
    title = arg(args.title),
    content = arg(args.content),
    path = arg(args.path),
    filetype = arg(args.filetype),
    reuse = arg(args.reuse),
    focus = arg(args.focus),
    root = session_root(req),
  })
  if not buf then
    return nil, err
  end
  return "shown"
end

return M
