---@brief Context providers `{file}` and `{this}`: references to the current file.

local M = {}

---`{file}`: a reference to the current file, e.g. `@src/main.lua` for Claude.
---@param ctx duet.Context
---@return duet.ContextResult|nil
function M.file(ctx)
  local context = require("duet.context")
  local path = context.buf_path(ctx.buf)
  if not path then
    return nil
  end
  return {
    text = context.ref(ctx, path),
    data = { path = context.relpath(ctx, path), filetype = vim.bo[ctx.buf].filetype },
  }
end

---`{this}`: a reference to the range given, or to the cursor line. Its `detail` (what
---`get_context` gives) is the reference in duet's `path:L10-L20` format followed by those whole
---lines as a fenced code block with the file's language; lines that are all blank give the
---reference alone.
---@param ctx duet.Context
---@return duet.ContextResult|nil
function M.this(ctx)
  local context = require("duet.context")
  local path = context.buf_path(ctx.buf)
  if not path then
    return nil
  end
  local range = ctx.range and { ctx.range.start_line, ctx.range.end_line } or { ctx.cursor[1], ctx.cursor[1] }
  local rel = context.relpath(ctx, path)
  local location = context.location(rel, range)
  local code = table.concat(vim.api.nvim_buf_get_lines(ctx.buf, range[1] - 1, range[2], false), "\n")
  local filetype = vim.bo[ctx.buf].filetype
  local detail = location
  if vim.trim(code) ~= "" then
    local fence = require("duet.context.providers.selection").fence(code)
    detail = table.concat({ location, fence .. filetype, code, fence }, "\n")
  end
  return {
    text = context.ref(ctx, path, range),
    detail = detail,
    data = { path = rel, start_line = range[1], end_line = range[2] },
  }
end

return M
