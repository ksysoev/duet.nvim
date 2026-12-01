---@brief File links in agent output: find `path:line` references in terminal text, resolve
--- them against the session's root and open them in a code window. See |duet-links|.
---
--- This module looks links up in buffers, opens, follows and jumps to them, and highlights
--- them; `duet.open` picks the window a link opens in. Parsing (`duet.links.parse`) and
--- finding (`duet.links.find`, given a resolver and a file check) are pure; resolving
--- (`duet.links.resolve`) only touches the filesystem.
--- OSC 8 hyperlinks are tracked in `duet.links.osc8` and mouse clicks handled in
--- `duet.links.mouse`; their public functions are re-exported here, as the
--- same functions (bound when this module loads).

local find = require("duet.links.find")
local mouse = require("duet.links.mouse") -- mouse.lua does not require duet.links at load
-- Named so that the locals `osc8` and `resolve` in at() do not shadow them.
local osc8_links = require("duet.links.osc8")
local parse = require("duet.links.parse")
local resolving = require("duet.links.resolve")

local is_file = find.is_file
local osc8_at = osc8_links.link_at

local M = {}

M.parse_ref, M.parse = parse.parse_ref, parse.parse
M.resolve, M.resolver = resolving.resolve, resolving.resolver
M.find = find.find
M.cell_to_byte, M.attach_osc8 = osc8_links.cell_to_byte, osc8_links.attach_osc8
M.click_keys, M.counted_clicks, M.click, M.health = mouse.click_keys, mouse.counted_clicks, mouse.click, mouse.health

local FLASH_MS = 300
local NO_LINK = "links: no file link under the cursor"

local hl_ns = vim.api.nvim_create_namespace("duet.links")
local flash_ns = vim.api.nvim_create_namespace("duet.links.flash")

-- Buffers --------------------------------------------------------------------

---The root that paths in `buf` are relative to: its duet session's root, else the one a
---new session would get.
---@param buf integer
---@return string
function M.cwd(buf)
  local terminal = require("duet.terminal")
  local session = terminal.session_of(buf)
  return session and session.root or terminal.root()
end

---@param buf integer
---@param row integer 1-based
---@return string
local function get_line(buf, row)
  return vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
end

---Whether a (1-based row, 1-based byte col) position is on a link, or its wrapped tail.
---@param link duet.Link
---@param row integer
---@param col integer
---@return boolean
local function contains(link, row, col)
  local tail = link.tail
  return (link.row == row and link.s <= col and col <= link.e)
    or (tail ~= nil and tail.row == row and tail.s <= col and col <= tail.e)
end

---The width of the terminal in `buf`: Neovim sizes it to the widest window showing it.
---Nil for other buffers, whose lines do not wrap.
---@param buf integer
---@return integer|nil
local function term_width(buf)
  if vim.bo[buf].buftype ~= "terminal" then
    return nil
  end
  local width
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local cells = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
    width = math.max(width or 0, cells)
  end
  return width
end

---@class duet.links.Lookups what resolved_links() resolves with: one resolver, and memos
---of what it and the file check gave by row (see duet.links.FindOpts)
---@field resolve fun(path: string): string|nil
---@field memo fun(row: integer, key: string): duet.links.Memo

---Links that resolve in rows `first` to `last` of `buf`, including those that wrap into
---the range from the row above or out of it into the row below.
---@param buf integer
---@param first integer
---@param last integer
---@param cwd string
---@param lookups? duet.links.Lookups default: a new resolver for `cwd`, asked afresh
---@return duet.Link[]
local function resolved_links(buf, first, last, cwd, lookups)
  local from = math.max(first - 1, 1)
  local to = math.min(last + 1, vim.api.nvim_buf_line_count(buf))
  local lines = vim.api.nvim_buf_get_lines(buf, from - 1, to, false)
  local links = M.find(lines, {
    first = from,
    width = term_width(buf),
    resolve = lookups and lookups.resolve or M.resolver(cwd),
    memo = lookups and lookups.memo,
  })
  return vim.tbl_filter(function(link)
    local tail = link.tail
    return (link.row >= first and link.row <= last) or (tail ~= nil and tail.row >= first and tail.row <= last)
  end, links)
end

---The link at a position in `win`, resolved. An OSC 8 hyperlink there comes first.
---@param win integer
---@param row integer 1-based buffer row
---@param col integer 1-based byte column
---@return duet.Link|nil link
---@return string|nil err a link that does not resolve, or no link at all
function M.at(win, row, col)
  local buf = vim.api.nvim_win_get_buf(win)
  local cwd = M.cwd(buf)
  local osc8 = osc8_at(buf, row, col, cwd)
  if osc8 then
    return osc8
  end
  for _, link in ipairs(resolved_links(buf, row, row, cwd)) do
    if contains(link, row, col) then
      return link
    end
  end
  -- Say why a reference under the cursor is not a link. Parsed as find() does, the text
  -- of a grep context line is not part of its reference.
  local resolve = M.resolver(cwd)
  local exists = function(path)
    local abs = resolve(path)
    return abs ~= nil and is_file(abs)
  end
  for _, link in ipairs(M.parse(get_line(buf, row), { exists = exists })) do
    if link.s <= col and col <= link.e then
      local _, err = resolve(link.path)
      return nil, err or NO_LINK
    end
  end
  return nil, NO_LINK
end

---The link under the cursor in `win`, resolved. An OSC 8 hyperlink there comes first.
---@param win? integer default: the current window
---@return duet.Link|nil link
---@return string|nil err a link that does not resolve, or no link at all
function M.at_cursor(win)
  win = win or vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(win)
  return M.at(win, cursor[1], cursor[2] + 1)
end

---The link under the mouse, from |getmousepos()| in a mapping for a click, resolved. Only
---text in a duet terminal counts.
---@return duet.Link|nil link
---@return integer|nil win the window clicked, when the click was on a duet terminal's text
function M.at_mouse()
  local pos = vim.fn.getmousepos()
  local win = pos.winid
  if win == 0 or pos.line == 0 or not vim.api.nvim_win_is_valid(win) then
    return nil, nil -- the command line, a status line or a separator
  end
  if pos.wincol <= vim.fn.getwininfo(win)[1].textoff then
    return nil, nil -- the number, sign or fold column, where `column` is 1
  end
  if require("duet.terminal").session_of(vim.api.nvim_win_get_buf(win)) == nil then
    return nil, nil
  end
  return (M.at(win, pos.line, pos.column)), win
end

---The first and last buffer rows shown in `win`.
---@param win integer
---@return integer first
---@return integer last
local function visible_rows(win)
  local rows = vim.api.nvim_win_call(win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$") }
  end)
  return rows[1], rows[2]
end

---Links in the lines `win` shows that resolve, in order.
---@param win? integer default: the current window
---@return duet.Link[]
function M.visible(win)
  win = win or vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local first, last = visible_rows(win)
  return resolved_links(buf, first, last, M.cwd(buf))
end

-- Opening --------------------------------------------------------------------

local function define_highlights()
  vim.api.nvim_set_hl(0, "DuetLink", { link = "Underlined", default = true })
  vim.api.nvim_set_hl(0, "DuetLinkFlash", { link = "IncSearch", default = true })
end

local hl_autocmd
local function ensure_highlights()
  define_highlights()
  if not hl_autocmd then
    hl_autocmd = vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("duet.links.hl", { clear = true }),
      desc = "duet: define link highlights",
      callback = define_highlights,
    })
  end
end

---@param value integer
---@param low integer
---@param high integer
---@return integer
local function clamp(value, low, high)
  return math.max(low, math.min(value, high))
end

---Open a link in a code window (see |duet-links| for which one), put the cursor on its
---line and column, center the view and briefly highlight the line or range. The window
---is focused. The window choice, the retries and the modes are those of
---`duet.open.open()`, with the link's terminal (the current buffer's session) as `from`.
---@param link duet.Link|{ path: string, line?: integer, end_line?: integer, col?: integer, abs?: string }
---@param opts? { cwd?: string } where a relative, unresolved path is resolved from
---@return boolean|nil ok
---@return string|nil err
function M.open(link, opts)
  local abs, err = link.abs, nil
  if not abs then
    abs, err = M.resolve(link.path, (opts or {}).cwd or M.cwd(0))
    if not abs then
      return nil, err
    end
  end
  ensure_highlights()
  local session = require("duet.terminal").session_of(0)
  local win, _, reason = require("duet.open").open({
    path = abs,
    line = link.line,
    end_line = link.end_line,
    col = link.col,
    from = session,
  })
  if not win then
    return nil, ("links: cannot open '%s': %s"):format(link.path, reason)
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if not link.line or vim.fn.isdirectory(abs) == 1 then
    return true
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local first = clamp(link.line, 1, count)
  local last = clamp(link.end_line or first, first, count)
  vim.hl.range(buf, flash_ns, "DuetLinkFlash", { first - 1, 0 }, { last - 1, 0 }, {
    regtype = "V",
    timeout = FLASH_MS,
  })
  return true
end

---Open the link under the cursor (the `"open_link"` key action). Problems are shown
---with a notification.
---@param opts? { fallback?: string } with no reference under the cursor, run these keys'
---built-in action (as with `:normal!`) instead of saying so
function M.follow(opts)
  local link, err = M.at_cursor()
  local ok = link ~= nil ---@type boolean|nil
  if link then
    ok, err = M.open(link)
  elseif err == NO_LINK and opts and opts.fallback then
    vim.cmd.normal({ args = { vim.v.count1 .. vim.keycode(opts.fallback) }, bang = true })
    return
  end
  if not ok then
    require("duet.util").notify(err or "links: nothing to open", vim.log.levels.WARN)
  end
end

---Move the cursor to the next (`dir` 1) or previous (`dir` -1) link in the visible
---lines, `count` times (the `"next_link"` and `"prev_link"` key actions).
---@param dir 1|-1
---@param count? integer default: v:count1
function M.jump(dir, count)
  count = count or vim.v.count1
  local win = vim.api.nvim_get_current_win()
  local top = visible_rows(win)
  -- Where the cursor goes on each link: its start, or the part on the next row when the
  -- start is above the window.
  local stops = vim.tbl_map(function(link)
    local part = (link.row < top and link.tail) or link
    return { row = part.row, s = part.s, e = part.e, link = link }
  end, M.visible(win))
  local cursor = vim.api.nvim_win_get_cursor(win)
  local row, col = cursor[1], cursor[2] + 1
  local target
  for _ = 1, count do
    local step
    if dir > 0 then
      for _, stop in ipairs(stops) do
        if stop.row > row or (stop.row == row and stop.s > col) then
          step = stop
          break
        end
      end
    else
      for i = #stops, 1, -1 do
        local stop = stops[i]
        -- A link the cursor is inside is not the previous one.
        if (stop.row < row or (stop.row == row and stop.e < col)) and not contains(stop.link, row, col) then
          step = stop
          break
        end
      end
    end
    if not step then
      break
    end
    target, row, col = step, step.row, step.s
  end
  if not target then
    require("duet.util").notify(
      ("links: no %s link in the visible output"):format(dir > 0 and "next" or "previous"),
      vim.log.levels.WARN
    )
    return
  end
  vim.api.nvim_win_set_cursor(win, { target.row, target.s - 1 })
end

-- Highlighting ---------------------------------------------------------------

-- What a highlight() pass found missing (no such file, or not a file) is looked up again by
-- a pass this long after: a row drawn before its file is written (a tool call waiting for
-- permission) is underlined once it is. What it found stays until the row changes.
local MISS_TTL_MS = 1000

---@class duet.links.RowMemo: duet.links.Memo
---@field at number when its misses were looked up (the pass's `now`, see highlight())

-- What highlight() looked up in each buffer while its root and git root stay the same: the
-- git root (nil: not looked up yet, false: none), and by buffer row and text, the memos of
-- the rows of the last pass (see duet.links.FindOpts). Forgotten when the buffer is unloaded.
---@type table<integer, { cwd: string, git: string|false|nil, rows: table<string, duet.links.RowMemo> }>
local looked_up = {}

---`memo` as a pass at `now` uses it: without its misses once they are MISS_TTL_MS old.
---@param memo duet.links.RowMemo
---@param now number
---@return duet.links.RowMemo
local function current(memo, now)
  if now - memo.at < MISS_TTL_MS then
    return memo
  end
  local kept = { paths = {}, files = {}, at = now }
  for path, abs in pairs(memo.paths) do
    if abs then
      kept.paths[path] = abs
    end
  end
  for abs, file in pairs(memo.files) do
    if file then
      kept.files[abs] = file
    end
  end
  return kept
end

---The lookups for a highlight() pass over `buf`, shared by its windows: a row with the text
---the last pass saw in it is not looked up again. Call `done` at the end of the pass, to keep
---the rows of this pass only.
---@param buf integer
---@param cwd string
---@param now number the time of the pass, in milliseconds
---@return duet.links.Lookups lookups
---@return fun() done
local function pass_lookups(buf, cwd, now)
  local state = looked_up[buf]
  if not state then
    vim.api.nvim_create_autocmd("BufUnload", {
      buffer = buf,
      once = true,
      desc = "duet: forget the links looked up",
      callback = function()
        looked_up[buf] = nil
      end,
    })
  end
  if not state or state.cwd ~= cwd then
    state = { cwd = cwd, rows = {} }
    looked_up[buf] = state
  end
  -- The git root is looked up only when a relative path needs it, and a found one stays.
  -- While none is found, each pass whose resolver needs it looks again, so that a repo made
  -- since (git init) counts: what was looked up without it is then forgotten, and looked up
  -- afresh by the next pass.
  local util = require("duet.util")
  local seen = {}
  local resolve = M.resolver(cwd, function()
    if not state.git then
      local git = util.git_root(cwd) or false
      if git and state.git == false then
        state.rows, seen = {}, {}
      end
      state.git = git
    end
    return state.git
  end)
  local lookups = {
    resolve = resolve,
    -- By row and text: a new row with the text of another one is looked up afresh.
    memo = function(row, text)
      local key = row .. ":" .. text
      local memo = seen[key]
      if not memo then
        local last = state.rows[key]
        memo = last and current(last, now) or { paths = {}, files = {}, at = now }
        seen[key] = memo
      end
      return memo
    end,
  }
  return lookups, function()
    state.rows = seen
  end
end

---Underline the links that resolve in every window showing `buf`. A row with the same text
---as in the last pass keeps the files found for it then: a file deleted since is no longer
---underlined once the row changes. A missing file is looked up again after a second.
---@param buf integer
---@param opts? { now?: number } `now`: the time of the pass in milliseconds, which the
---  lookups are dated with and their age measured against (default `vim.uv.hrtime() / 1e6`).
---  The buffer's automatic passes use that default clock, so passes that give `now` on a
---  buffer also highlighted automatically must take it from the same clock.
function M.highlight(buf, opts)
  -- A pass scheduled before an unload can run after it.
  if not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  ensure_highlights()
  vim.api.nvim_buf_clear_namespace(buf, hl_ns, 0, -1)
  local cwd = M.cwd(buf)
  local now = opts and opts.now or vim.uv.hrtime() / 1e6
  local lookups, done = pass_lookups(buf, cwd, now)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local first, last = visible_rows(win)
    for _, link in ipairs(resolved_links(buf, first, last, cwd, lookups)) do
      for _, part in ipairs({ link, link.tail }) do
        pcall(vim.api.nvim_buf_set_extmark, buf, hl_ns, part.row - 1, part.s - 1, {
          end_col = part.e,
          hl_group = "DuetLink",
        })
      end
    end
  end
  done()
end

-- The buffers attach_highlighter() keeps underlined, until they are unloaded.
---@type table<integer, true>
local highlighted = {}

---Keep the links in `buf` underlined while its output changes or it scrolls, at most once
---per `links.debounce_ms`. Stops when the buffer is unloaded. A buffer already attached
---is left as it is.
---@param buf integer
function M.attach_highlighter(buf)
  if highlighted[buf] then
    return
  end
  highlighted[buf] = true
  local timer = assert(vim.uv.new_timer())
  local group = vim.api.nvim_create_augroup("duet.links.buf" .. buf, { clear = true })
  local function schedule()
    -- Throttle rather than debounce: output that never stops (a spinner) still gets its
    -- links underlined, at most once per debounce_ms.
    if timer:is_active() then
      return
    end
    local delay = require("duet.config").get().links.debounce_ms
    timer:start(delay, 0, function()
      vim.schedule(function()
        M.highlight(buf)
      end)
    end)
  end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedT", "BufWinEnter" }, {
    group = group,
    buffer = buf,
    desc = "duet: highlight links",
    callback = schedule,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: highlight links",
    callback = function()
      for key in pairs(vim.v.event) do
        local win = tonumber(key)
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
    desc = "duet: stop highlighting links",
    callback = function()
      highlighted[buf] = nil
      timer:stop()
      timer:close()
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  schedule()
end

return M
