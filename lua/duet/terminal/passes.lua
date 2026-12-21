---@brief Throttled passes over a terminal buffer: run a function on the buffer while its output
--- changes, a window showing it scrolls, or it is shown, at most once per `links.debounce_ms`
--- (read at each change), and once when attached. The link highlighter (duet.links) and the
--- placeholder highlighter (duet.context.highlight) run their passes through it.

local M = {}

-- The passes attached, by buffer then key, until the buffer is unloaded.
---@type table<integer, table<string, true>>
local attached = {}

---Run `pass(buf)` while the output of `buf` changes, a window showing it scrolls or it is
---shown, at most once per `links.debounce_ms`, and once now (after that delay). Throttled
---rather than debounced: output that never stops (a spinner) still gets its passes. Stops when
---the buffer is unloaded. A `key` already attached to `buf` is left as it is. Without a timer
---(vim.uv.new_timer() fails), nothing is attached, logged.
---@param buf integer
---@param key string names the pass, e.g. `"links"`: its augroup is `duet.<key>.buf<buf>`
---@param desc string what the pass does, for the autocommands, e.g. `"highlight links"`
---@param pass fun(buf: integer) called from the main loop; may find the buffer unloaded
function M.attach(buf, key, desc, pass)
  if attached[buf] and attached[buf][key] then
    return
  end
  local timer, err = vim.uv.new_timer()
  if not timer then
    -- The terminal works without its passes: fail open.
    require("duet.log").warn("terminal: cannot %s: %s", desc, err)
    return
  end
  attached[buf] = attached[buf] or {}
  attached[buf][key] = true
  local group = vim.api.nvim_create_augroup(("duet.%s.buf%d"):format(key, buf), { clear = true })
  local function schedule()
    if timer:is_active() then
      return
    end
    local delay = require("duet.config").get().links.debounce_ms
    timer:start(delay, 0, function()
      vim.schedule(function()
        pass(buf)
      end)
    end)
  end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedT", "BufWinEnter" }, {
    group = group,
    buffer = buf,
    desc = "duet: " .. desc,
    callback = schedule,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: " .. desc,
    callback = function()
      for win_key in pairs(vim.v.event) do
        local win = tonumber(win_key)
        if win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
          schedule()
          return
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = buf,
    desc = "duet: stop: " .. desc,
    callback = function()
      if attached[buf] then
        attached[buf][key] = nil
        if next(attached[buf]) == nil then
          attached[buf] = nil
        end
      end
      timer:stop()
      timer:close()
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  schedule()
end

---The (1-based, inclusive) first and last rows `win` shows.
---@param win integer
---@return integer first
---@return integer last
function M.visible_rows(win)
  local rows = vim.api.nvim_win_call(win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$") }
  end)
  return rows[1], rows[2]
end

return M
