---@brief Placeholders typed in the agent's prompt, highlighted in its terminal: each registered
--- `{name}` (|duet.context.names()|) on the lines a window shows, the input box and the history
--- alike, gets |hl-DuetPlaceholder|. The passes run on the link highlighter's events and throttle
--- (duet.terminal.passes); each reads the names and `placeholders.enabled` again, so a provider
--- registered later is highlighted, and the option off clears the highlights. Finding
--- (`M.find`) is pure. See |duet-context-typed|.

local M = {}

local ns = vim.api.nvim_create_namespace("duet.placeholders")

---The placeholders in `line` whose name is in `known`, in order: `s` and `e` are the 1-based
---byte columns of the braces (inclusive). Pure.
---@param line string
---@param known string[] the registered provider names
---@return { name: string, s: integer, e: integer }[]
function M.find(line, known)
  local found = {}
  for s, name, e in line:gmatch("(){([%w_]+)}()") do
    if vim.list_contains(known, name) then
      found[#found + 1] = { name = name, s = s, e = e - 1 }
    end
  end
  return found
end

local function define_highlights()
  vim.api.nvim_set_hl(0, "DuetPlaceholder", { link = "Special", default = true })
end

local hl_autocmd
local function ensure_highlights()
  define_highlights()
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("duet.placeholders.hl", { clear = true }),
      desc = "duet: define placeholder highlights",
      callback = define_highlights,
    })
  end
end

---Highlight the registered placeholders on the lines each window showing `buf` shows, after
---clearing the last pass's; with `placeholders.enabled` off, only clear them.
---@param buf integer
function M.highlight(buf)
  -- A pass scheduled before an unload can run after it.
  if not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not require("duet.config").get().placeholders.enabled then
    return
  end
  ensure_highlights()
  local known = require("duet.context").names()
  local visible_rows = require("duet.terminal.passes").visible_rows
  local done = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local first, last = visible_rows(win)
    local lines = vim.api.nvim_buf_get_lines(buf, first - 1, last, false)
    for i, line in ipairs(lines) do
      local row = first + i - 2
      if not done[row] then
        done[row] = true
        for _, p in ipairs(M.find(line, known)) do
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, p.s - 1, {
            end_col = p.e,
            hl_group = "DuetPlaceholder",
          })
        end
      end
    end
  end
end

---Keep the registered placeholders in `buf` highlighted while its output changes or it
---scrolls (duet.terminal.passes). Stops when the buffer is unloaded. A buffer already
---attached is left as it is.
---@param buf integer
function M.attach(buf)
  require("duet.terminal.passes").attach(buf, "placeholders", "highlight placeholders", M.highlight)
end

return M
