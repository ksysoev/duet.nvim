---@brief The `show` MCP tool: the agent shows the user a document (markdown by default) or a
--- file, read-only, in an editor buffer (see duet.show). Returns at once. See |duet-tools|.

local M = {}

---Run `show`: show the document (see |duet.show()|).
---@param args table the tool's arguments: title, content or path, filetype, reuse, focus
---@param req duet.broker.Request
---@return string|nil text "shown"
---@return string|nil err
function M.call(args, req)
  local common = require("duet.tools.common")
  local arg = common.arg
  args = arg(args) or {}
  local buf, err = require("duet.show").show({
    title = arg(args.title),
    content = arg(args.content),
    path = arg(args.path),
    filetype = arg(args.filetype),
    reuse = arg(args.reuse),
    focus = arg(args.focus),
    root = (common.session(req, "fallback", "show")),
  })
  if not buf then
    return nil, err
  end
  return "shown"
end

return M
