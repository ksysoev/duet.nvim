---@brief Context provider `{visible}`: the lines the code window shows, rendered as
--- `{selection}` renders a range of lines.

local M = {}

---`{visible}`: the window's visible lines (`w0` to `w$`) as a fenced code block, below a
---`path:L10-L20` line.
---@param ctx duet.Context
---@return duet.ContextResult|nil
function M.visible(ctx)
  local win = ctx.win
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= ctx.buf then
    return nil
  end
  ---@type duet.Range
  local range = { start_line = vim.fn.line("w0", win), end_line = vim.fn.line("w$", win), mode = "line" }
  return require("duet.context.providers.selection").selection(vim.tbl_extend("force", ctx, { range = range }))
end

return M
