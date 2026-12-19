---@brief An explanation's page (|duet-explain-pages|): while the overview (not empty) or a text
--- step (no file) is current, a float over the review tab's diff area (the region of its diff
--- windows, not the panel) shows the position's whole text (duet.review.explain.compose): its
--- markdown drawn by Neovim's treesitter highlighting in a buffer of filetype `duet_explain_page`
--- ('conceallevel' 2: the markers and the fence lines hidden), each ```mermaid fence's diagram in
--- its place, rendered by duet.diagrams (`rendering…` while pending, the reason and the source of
--- one that failed). Prose is wrapped to compose.PROSE_WIDTH, or the diff area's width when
--- narrower, again on a resize. The float is sized to its content up to
--- that area (scrolled beyond); a wider diagram widens it to the left, over the panel, its right
--- edge kept, up to the editor's left edge (#602). The markdown is drawn only when the markdown
--- and markdown_inline parsers are there and the markdown highlights query hides fence lines
--- (`conceal_lines`, as Neovim's own does; another one on 'runtimepath' may not): else, logged
--- once, as markdown off. Its title is `Overview` or `Step <g>.<i>`, with
--- ` · gm, zl/zh scroll` while a line is wider than the float (` · zl/zh scroll` while the float
--- has the focus, set again as the focus enters or leaves it: WinEnter); a row cut there shows `→`
--- (DuetDiagramHint) in its last column, a row with text left of the view (scrolled) `←` in its
--- first, drawn again when it scrolls (WinScrolled). Composed again (a render's result, a resize,
--- the option), the page keeps the reader where they are: the line at the top of the view, and
--- the cursor's, stay on the source line they showed (keep()). It closes when a position without a page
--- becomes current and when the explanation ends, shows only in the review's tab, and is laid out
--- again on a resize. A page opens with the focus in it (set()'s `focus`: the overview's when the
--- explanation opens, a step key or <CR> that goes to a page; a click on the panel keeps the
--- panel's; a float that opens later in that visit, no diff area or another tab current at first,
--- takes it then, unless the user typed a key meanwhile: vim.on_key while the focus is pending),
--- the cursor on its first line shown; stepping from a page to another keeps the
--- window the focus first came from. In it, the target's keys (the explanation's step, group,
--- reviewed and page keys, the review's help) are mapped, and `q` closes it for this visit of the
--- position, as `:q` does, back to the window the focus came from (the review stays). The page
--- key (|duet-config-review-explain-page|, `gm`) closes it in the float the same way, moves the
--- focus into it when it is shown without the focus, and opens it again (focused) once closed,
--- until the position is gone to again. title(), geometry(), cut(), markers() and border() are
--- pure.

local M = {}

-- The float's buffer name, its filetype and the namespace of its highlights.
local NAME = "duet://explain-page"
local FILETYPE = "duet_explain_page"
local ns = vim.api.nvim_create_namespace("duet.explain.page")
-- The namespace of the cut rows' markers (→ and ←).
local marks_ns = vim.api.nvim_create_namespace("duet.explain.page.marks")

---The float's title: `name` (`Overview`, `Step 1.2`); with ` · <key>, zl/zh scroll` when its
---content is cut (`cut`): the key focuses the float, where zl/zh scroll it (` · zl/zh scroll`
---without a key).
---@param name string
---@param cut? boolean a line is wider than the float
---@param key? string the page key (review.explain.page)
---@return string
function M.title(name, cut, key)
  if not cut then
    return name
  end
  return key and ("%s · %s, zl/zh scroll"):format(name, key) or name .. " · zl/zh scroll"
end

---Whether a line of `widths` (the lines' widths as shown) is wider than `width` cells: the float
---cuts it.
---@param widths integer[]
---@param width integer
---@return boolean
function M.cut(widths, width)
  for _, w in ipairs(widths) do
    if w > width then
      return true
    end
  end
  return false
end

---A marker of a cut row: its row (0-based) and the side its text goes on, `">"` (past the
---view's right edge) or `"<"` (left of the view).
---@class duet.explain.PageMarker
---@field row integer
---@field side "<"|">"

---The markers of lines as wide as `widths` (as shown) in a view `width` cells wide scrolled
---`leftcol` cells: `<` for a line with text left of the view, `>` for one that goes on past its
---right edge.
---@param widths integer[]
---@param leftcol integer
---@param width integer
---@return duet.explain.PageMarker[]
function M.markers(widths, leftcol, width)
  local out = {} ---@type duet.explain.PageMarker[]
  for i, cells in ipairs(widths) do
    if leftcol > 0 and cells > 0 then
      out[#out + 1] = { row = i - 1, side = "<" }
    end
    if cells > leftcol + width then
      out[#out + 1] = { row = i - 1, side = ">" }
    end
  end
  return out
end

---Whether the markdown highlights query, `texts` the texts of its files, hides a fenced block's
---fence lines: it uses the `conceal_lines` metadata (Neovim's own does).
---@param texts string[]
---@return boolean
function M.hides_fences(texts)
  for _, text in ipairs(texts) do
    if text:find("conceal_lines", 1, true) then
      return true
    end
  end
  return false
end

---Where line `line` (1-based) of the page `before` is in the page `after`: the same row of its
---source line (compose's `sources`) when that line has as many rows as before, else its first
---row; nil when the source line is gone.
---@param before duet.explain.PageLines
---@param after duet.explain.PageLines
---@param line integer
---@return integer|nil
function M.keep(before, after, line)
  local source = before.sources[line]
  if not source then
    return nil
  end
  ---@param page duet.explain.PageLines
  ---@return integer|nil first
  ---@return integer count
  local function rows_of(page)
    local first, count = nil, 0
    for i, s in ipairs(page.sources) do
      if s == source then
        first, count = first or i, count + 1
      end
    end
    return first, count
  end
  local from, was = rows_of(before)
  local to, now = rows_of(after)
  if not (from and to) then
    return nil
  end
  return was == now and to + line - from or to
end

---A region of the editor's grid: its top-left cell (0-based) and its size.
---@class duet.explain.Area
---@field row integer
---@field col integer
---@field width integer
---@field height integer

---The columns of the editor's grid the float may widen into: its first (0-based) and how many.
---@class duet.explain.Room
---@field col integer
---@field width integer

---The float's window config over `area` for content of lines as wide as `widths` (as shown),
---`rows` of them shown: at its top-left, sized to the content (and the title) up to the area with
---the border (one cell each side), at least 1 by 1; without a border (`bordered` false) no title,
---and the whole area. With `room`, content wider than the area widens the float to the left, its
---right edge kept at the area's, as far as it needs but not past `room`'s left edge.
---@param area duet.explain.Area
---@param widths integer[]
---@param rows integer
---@param title string
---@param bordered boolean
---@param room? duet.explain.Room
---@return vim.api.keyset.win_config
function M.geometry(area, widths, rows, title, bordered, room)
  -- Without a border there is no title (Neovim refuses one) and no border cell to leave.
  local edge = bordered and 2 or 0
  local needed = bordered and vim.fn.strdisplaywidth(title) + 2 or 1
  for _, w in ipairs(widths) do
    needed = math.max(needed, w)
  end
  local col = area.col
  local width = math.max(1, math.min(needed, area.width - edge))
  if room and needed > width then
    local right = math.min(area.col + area.width, room.col + room.width)
    col = math.min(area.col, math.max(room.col, right - needed - edge))
    width = math.max(1, math.min(needed, right - col - edge))
  end
  local height = math.max(1, math.min(rows, area.height - edge))
  local config = { relative = "editor", row = area.row, col = col, width = width, height = height } ---@type vim.api.keyset.win_config
  if bordered then
    config.title = (" %s "):format(title)
    config.title_pos = "left"
  end
  return config
end

---Whether the float has a border, and the border to open it with: 'winborder' when the user set
---one (nil: Neovim's), else a rounded one; none with 'winborder' "none".
---@param winborder string|nil the 'winborder' option
---@return boolean bordered
---@return string|nil border
function M.border(winborder)
  if winborder == nil or winborder == "" then
    return true, "rounded"
  end
  return winborder ~= "none", nil
end

---The diff's windows of a review.
---@class duet.explain.DiffWindows
---@field old? integer
---@field new? integer

---A key mapped on the page's buffer.
---@class duet.explain.PageKey
---@field lhs string
---@field desc string
---@field run fun()

---What an explanation's page reaches the review through.
---@class duet.explain.PageTarget
---@field windows fun(): duet.explain.DiffWindows|nil the diff's windows, nil once the review closed
---@field tab fun(): integer|nil the review's tab
---@field key fun(): string|nil the page key, nil when it is left out
---@field keys fun(): duet.explain.PageKey[] the keys mapped in the float (the page key among them, which calls key())

---An explanation's page float.
---@class duet.explain.Page
---@field target duet.explain.PageTarget
---@field nth integer the explanation's number, for its augroup
---@field pos integer|nil the position shown
---@field parts duet.markdown.Part[]|nil the page's parts (model.page_parts()); nil: no page here
---@field name string the page's name in its title (`Overview`, `Step 1.2`)
---@field results table<integer, duet.explain.DiagramResult> its diagrams' results so far, by index (replaced for another position)
---@field started table<integer, true> the renders started for `results`
---@field composed duet.explain.PageLines|nil the lines in the buffer
---@field buf integer|nil the float's buffer
---@field win integer|nil the float's window
---@field from integer|nil the window the focus came from into the float
---@field group integer|nil its augroup
---@field ended boolean the explanation ended: nothing more is shown
---@field dismissed? boolean closed by the user (`q`, `:q`, <C-w>c, the page key in it): not opened again until the page key or the next visit (set())
---@field top? boolean the view goes back to the top once the lines are written (another position)
---@field highlighted? boolean treesitter's markdown highlighting runs in the buffer
---@field failed? boolean treesitter's markdown highlighting could not start: the page is drawn as markdown off
---@field bordered? boolean the float, as opened, has a border (and a title)
---@field retrying? boolean a refresh that failed (the command-line window open) waits for it to close
---@field placing? boolean a place() asked for in the command-line window waits for it to close
---@field pending_focus? boolean this visit asked for the focus (set()'s `focus`) and the float has not had it yet: place() gives it once it opens the float, unless a key typed meanwhile dropped it (pend())
---@field typed_ns? integer the namespace of the vim.on_key handler that drops a pending focus, registered while it is pending
local Page = {}
Page.__index = Page
M.Page = Page

---The page float of explanation number `nth`, showing nothing yet (set()).
---@param nth integer
---@param target duet.explain.PageTarget
---@return duet.explain.Page
function Page.new(nth, target)
  local self = setmetatable({
    target = target,
    nth = nth,
    name = "",
    results = {},
    started = {},
    ended = false,
  }, Page)
  self:watch()
  return self
end

---The float's window, nil when it is not open.
---@return integer|nil
function Page:window()
  local win = self.win
  if win and vim.api.nvim_win_is_valid(win) then
    return win
  end
  self.win = nil
  return nil
end

---Close the float's window (its buffer stays).
function Page:close_window()
  local win = self:window()
  self.win = nil
  -- Not closed (E11 in the command-line window): still its window.
  if win and not pcall(vim.api.nvim_win_close, win, true) and vim.api.nvim_win_is_valid(win) then
    self.win = win
  end
end

---The diff area: the region of the review tab's diff windows (their winbars included), nil
---without one in the tab.
---@return duet.explain.Area|nil
function Page:area()
  local tab = self.target.tab()
  local wins = self.target.windows()
  if not (tab and wins) then
    return nil
  end
  local top, left, bottom, right
  for _, win in pairs(wins) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == tab then
      local pos = vim.api.nvim_win_get_position(win)
      local info = vim.fn.getwininfo(win)[1]
      top = math.min(top or pos[1], pos[1])
      left = math.min(left or pos[2], pos[2])
      bottom = math.max(bottom or 0, pos[1] + info.height + (info.winbar or 0))
      right = math.max(right or 0, pos[2] + info.width)
    end
  end
  if not top then
    return nil
  end
  return { row = top, col = left, width = right - left, height = bottom - top }
end

---The float's buffer, made the first time.
---@return integer
function Page:buffer()
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    return self.buf
  end
  local buf = require("duet.buf").scratch({ name = NAME, filetype = FILETYPE })
  self.buf = buf
  self.highlighted, self.failed = false, false
  local function map(lhs, desc, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  for _, key in ipairs(self.target.keys()) do
    map(key.lhs, key.desc, key.run)
  end
  -- After the target's keys: `q` is the page's own.
  map("q", "close the explanation's page for this visit, back to the window the focus came from", function()
    self:dismiss()
  end)
  return buf
end

---Whether the page is drawn as markdown: review.explain.markdown (read now) is on and treesitter's
---markdown highlighting runs in `buf` (started here; stopped when the option is off). A start that
---fails (a parser missing, a highlights query that hides no fence line) is logged once, and the
---page drawn as markdown off.
---@param buf integer
---@return boolean
function Page:markdown(buf)
  local on = require("duet.config").get().review.explain.markdown == true
  if on and not self.highlighted and not self.failed then
    -- Both parsers first: the markdown one injects markdown_inline, which, missing, would fail in
    -- each redraw rather than here. Treesitter's highlighter sets a buffer option through the
    -- autocmd window.
    local ok, err = pcall(function()
      for _, lang in ipairs({ "markdown", "markdown_inline" }) do
        local added, why = vim.treesitter.language.add(lang)
        if not added then
          error(("no %s parser: %s"):format(lang, why or "not found"), 0)
        end
      end
      -- A query that shows fence lines would show duet's fences, the float too short for them.
      local texts = {} ---@type string[]
      for _, file in ipairs(vim.treesitter.query.get_files("markdown", "highlights")) do
        local f = io.open(file, "rb")
        if f then
          texts[#texts + 1] = f:read("*a") or ""
          f:close()
        end
      end
      if not M.hides_fences(texts) then
        error("the markdown highlights query hides no fence line (conceal_lines)", 0)
      end
      require("duet.buf").away_from_terminal(function()
        vim.treesitter.start(buf, "markdown")
      end)
    end)
    if ok then
      self.highlighted = true
    else
      self.failed = true
      require("duet.log").warn("explain: the page drawn as plain text: %s", err)
    end
  elseif not on and self.highlighted then
    pcall(vim.treesitter.stop, buf)
    self.highlighted = false
  end
  return on and self.highlighted == true
end

---The width the page's prose is wrapped to: compose.PROSE_WIDTH, or the diff area's width (inside
---the border) when narrower.
---@return integer
function Page:prose_width()
  local compose = require("duet.review.explain.compose")
  local area = self:area()
  if not area then
    return compose.PROSE_WIDTH
  end
  -- The border of the float open, else the one it opens with.
  local bordered = self.bordered
  if not (bordered ~= nil and self:window()) then
    bordered = M.border(vim.o.winborder)
  end
  return math.max(1, math.min(compose.PROSE_WIDTH, area.width - (bordered and 2 or 0)))
end

---Compose the page again (a result, a resize, the option), write it into the float's buffer when
---it changed and show it as it should be (place()). The view's top line and the cursor's stay on
---the source lines they showed (keep()).
function Page:refresh()
  if self.ended or not self.parts then
    return
  end
  local buf = self:buffer()
  local markdown = self:markdown(buf)
  local before = self.composed
  local page = require("duet.review.explain.compose").lines(self.parts, {
    width = self:prose_width(),
    markdown = markdown,
    results = self.results,
  })
  local win = self:window()
  local view = win and not self.top and vim.api.nvim_win_call(win, vim.fn.winsaveview) or nil
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), page.lines) then
    require("duet.buf").set_lines(buf, page.lines)
  end
  self.composed = page
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, hl in ipairs(page.hls) do
    -- Above treesitter's highlights (a fenced block's).
    vim.api.nvim_buf_set_extmark(buf, ns, hl[1], hl[2], { end_col = hl[3], hl_group = hl[4], priority = 200 })
  end
  for _, o in ipairs(page.overlays) do
    vim.api.nvim_buf_set_extmark(
      buf,
      ns,
      o.row,
      o.col,
      { virt_text = { { o.text, o.hl } }, virt_text_pos = "overlay", priority = 200 }
    )
  end
  if win then
    local wo = vim.wo[win][0]
    wo.conceallevel = markdown and 2 or 0
    if self.top then
      pcall(vim.api.nvim_win_call, win, function()
        -- The cursor on the first line shown (not a hidden fence line): `j` and `zl` act at once.
        vim.fn.winrestview({ lnum = page.first, col = 0, topline = 1, leftcol = 0 })
      end)
    elseif view and before then
      -- The top line and the cursor's on the source lines they showed: a diagram above the view
      -- that gained or lost rows, or the text wrapped again to another width.
      local count = #page.lines
      local topline = M.keep(before, page, view.topline) or view.topline
      local lnum = M.keep(before, page, view.lnum) or view.lnum
      if topline ~= view.topline or lnum ~= view.lnum then
        pcall(vim.api.nvim_win_call, win, function()
          vim.fn.winrestview({
            topline = math.max(1, math.min(count, topline)),
            lnum = math.max(1, math.min(count, lnum)),
            col = view.col,
            leftcol = view.leftcol,
          })
        end)
      end
    end
  end
  self.top = nil
  self:place()
end

---Open the float, or lay it out again, over the diff area, while the review's tab is current and
---the position has a page not dismissed; else close it, or (another tab current) leave it. A
---float it opens for a visit that asked for the focus (set()'s `focus`) takes it (focus()).
function Page:place()
  if self.ended then
    return
  end
  -- No window opens, moves or closes from the command-line window (E11): once it is closed.
  if vim.fn.getcmdwintype() ~= "" then
    if not self.placing and self.group then
      self.placing = true
      require("duet.terminal.windows").when_cmdwin_closed(self.group, "duet: place the explanation's page", function()
        self.placing = false
        self:place()
      end)
    end
    return
  end
  local page = self.composed
  if not (self.parts and page) then
    self:close_window()
    return
  end
  local tab = self.target.tab()
  -- Closed by the user (`q`, `:q`, <C-w>c, the page key in it): not opened again in this visit.
  if self.dismissed or not tab or tab ~= vim.api.nvim_get_current_tabpage() then
    return
  end
  local area = self:area()
  if not area then
    self:close_window()
    return
  end
  local buf = self:buffer()
  local win = self:window()
  if win then
    -- Laid out with the border it was opened with.
    local ok, err = pcall(vim.api.nvim_win_set_config, win, self:config(area, page, self.bordered ~= false))
    if not ok then
      require("duet.log").warn("explain: the page's float not laid out again: %s", err)
    end
    self:mark()
    return
  end
  local bordered, border = M.border(vim.o.winborder)
  self.bordered = bordered
  local config = self:config(area, page, bordered)
  config.border = border
  config.focusable = true
  config.style = "minimal"
  config.noautocmd = true
  local ok, opened = pcall(vim.api.nvim_open_win, buf, false, config)
  if not ok then
    require("duet.log").warn("explain: the page's float not opened: %s", opened)
    return
  end
  win = opened
  self.win = win
  -- A new window takes the current one's options: a diff window's would join the diff.
  local wo = vim.wo[win][0]
  wo.diff = false
  wo.scrollbind = false
  wo.cursorbind = false
  wo.foldenable = false
  wo.wrap = false
  wo.winbar = ""
  wo.spell = false
  wo.list = false
  wo.cursorline = false
  -- The markdown's markers and fence lines hidden, on the cursor's line too.
  wo.conceallevel = self.highlighted and 2 or 0
  wo.concealcursor = "nc"
  self:mark()
  -- Opened later than the visit that asked for the focus (no diff area yet, the command-line
  -- window open, another tab current) and no key typed since: it takes the focus now.
  if self.pending_focus then
    self:focus()
  end
end

---The float's window config over `area` for `page` (geometry()): it may widen over the whole
---width of the editor; with a border, its title says it scrolls when a line is cut.
---@param area duet.explain.Area
---@param page duet.explain.PageLines
---@param bordered boolean
---@return vim.api.keyset.win_config
function Page:config(area, page, bordered)
  local config =
    M.geometry(area, page.widths, page.rows, M.title(self.name), bordered, { col = 0, width = vim.o.columns })
  if bordered and M.cut(page.widths, config.width) then
    config.title = self:cut_title()
  end
  return config
end

---The title of a cut float, as set in its config: the page key in it only while the float does
---not have the focus (in it the key closes it).
---@return string
function Page:cut_title()
  local win = self:window()
  local key = nil
  if not (win and vim.api.nvim_get_current_win() == win) then
    key = self.target.key()
  end
  return (" %s "):format(M.title(self.name, true, key))
end

---Set the title of the open, bordered float again for where the focus is now (cut_title()), when
---its content is cut; a failure is logged.
function Page:retitle()
  local win = self:window()
  local page = self.composed
  if not (win and page and self.bordered ~= false) or vim.fn.getcmdwintype() ~= "" then
    return
  end
  if not M.cut(page.widths, vim.api.nvim_win_get_width(win)) then
    return
  end
  local ok, err = pcall(vim.api.nvim_win_set_config, win, { title = self:cut_title(), title_pos = "left" })
  if not ok then
    require("duet.log").warn("explain: the page's title not set: %s", err)
  end
end

---Ask for the focus for this visit (`pending` true) or stop asking. While it is asked, a key the
---user types (vim.on_key, `typed` not empty: not one from a mapping) drops it, so a float that
---opens after the user acted does not take the focus; the handler only clears the flag (no
---window changes inside on_key) and goes once the focus is given or dropped.
---@param pending boolean
function Page:pend(pending)
  self.pending_focus = pending
  if pending then
    self.typed_ns = self.typed_ns or vim.api.nvim_create_namespace("duet.explain.page.typed." .. self.nth)
    vim.on_key(function(_, typed)
      if typed ~= nil and typed ~= "" and self.pending_focus then
        self.pending_focus = false
        vim.schedule(function()
          -- Not a focus asked for again meanwhile.
          if not self.pending_focus then
            self:pend(false)
          end
        end)
      end
    end, self.typed_ns)
  elseif self.typed_ns then
    vim.on_key(nil, self.typed_ns)
  end
end

---Draw the markers of the float's cut rows (markers()) for its width and scroll, in window
---columns, so they stay put while it scrolls; a failure is logged.
function Page:mark()
  local win = self:window()
  local buf = self.buf
  local page = self.composed
  if not (win and page and buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local ok, err = pcall(function()
    local width = vim.api.nvim_win_get_width(win)
    -- Scrolled past content that got narrower or a float that got wider: back to its last view.
    local widest = 0
    for _, w in ipairs(page.widths) do
      widest = math.max(widest, w)
    end
    local leftcol = vim.api.nvim_win_call(win, function()
      local view = vim.fn.winsaveview()
      local most = math.max(0, widest - width)
      if view.leftcol > most then
        vim.fn.winrestview({ leftcol = most })
        return most
      end
      return view.leftcol
    end)
    vim.api.nvim_buf_clear_namespace(buf, marks_ns, 0, -1)
    for _, marker in ipairs(M.markers(page.widths, leftcol, width)) do
      local right = marker.side == ">"
      vim.api.nvim_buf_set_extmark(buf, marks_ns, marker.row, 0, {
        virt_text = { { right and "→" or "←", "DuetDiagramHint" } },
        virt_text_pos = "overlay",
        virt_text_win_col = right and width - 1 or 0,
      })
    end
  end)
  if not ok then
    require("duet.log").warn("explain: the page's markers not drawn: %s", err)
  end
end

---Show the page `parts` of position `pos`, named `name` in its title (nil parts: no page here,
---the float closes, the focus first back to the window it came from when it is in the float).
---Each call is a visit: a page closed by the user opens again. Another position's page starts at
---its top, its diagrams' renders start; a result of a position no longer shown is dropped. With
---`opts.focus`, the float is focused once shown (focus()): now, or when place() opens it later
---in this visit unless the user typed a key meanwhile (pend()); a visit without it drops a focus
---still pending.
---@param pos integer
---@param parts duet.markdown.Part[]|nil
---@param name string
---@param opts? { focus?: boolean }
function Page:set(pos, parts, name, opts)
  if self.ended then
    return
  end
  if pos ~= self.pos then
    self.results, self.started = {}, {}
    self.top = true
  end
  self.pos, self.parts, self.name = pos, parts, name
  self.dismissed = false
  self:pend(parts ~= nil and (opts and opts.focus) == true)
  if not parts then
    self.composed = nil
    -- Not left to Neovim's choice of a window once the float closes.
    local win = self:window()
    if win and vim.api.nvim_get_current_win() == win then
      self:back()
    end
    self:close_window()
    return
  end
  local results, started = self.results, self.started
  for i, source in ipairs(require("duet.review.explain.compose").sources(parts)) do
    if not started[i] then
      started[i] = true
      require("duet.diagrams").render(source, function(lines, err)
        if self.ended or self.results ~= results then
          return
        end
        results[i] = { lines = lines, err = err }
        self:refresh_later()
      end)
    end
  end
  self:refresh()
  if self.pending_focus then
    self:focus()
  end
end

---refresh() for a render's result or a resize, which may come while the command-line window is
---open, where no buffer but its own can change (E11): then again once it is closed. Another
---failure is logged.
function Page:refresh_later()
  local ok, err = pcall(self.refresh, self)
  if ok or self.ended then
    return
  end
  if vim.fn.getcmdwintype() == "" or not self.group then
    require("duet.log").warn("explain: the page not drawn: %s", err)
    return
  end
  if self.retrying then
    return
  end
  self.retrying = true
  require("duet.terminal.windows").when_cmdwin_closed(self.group, "duet: draw the explanation's page", function()
    self.retrying = false
    self:refresh_later()
  end)
end

---Back to the window the focus came from into the float, else a diff window.
function Page:back()
  local from = self.from
  self.from = nil
  if from and vim.api.nvim_win_is_valid(from) and from ~= self.win then
    vim.api.nvim_set_current_win(from)
    return
  end
  local wins = self.target.windows() or {}
  -- Not ipairs(): the new window may be missing (a deleted file shown alone in the old one).
  for _, side in ipairs({ "new", "old" }) do
    local win = wins[side]
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
end

---Move the focus into the float, when it is open: the window the focus is in becomes the one to
---go back to (none when it is the float: a step from a page to another keeps it), and the cursor
---is not on a hidden fence line above the first line shown (a float just opened is on line 1).
---A focus pending for the visit is given.
function Page:focus()
  local win = self:window()
  if not win then
    return
  end
  self:pend(false)
  local current = vim.api.nvim_get_current_win()
  if current ~= win then
    self.from = current
    vim.api.nvim_set_current_win(win)
  end
  local first = self.composed and self.composed.first or 1
  if vim.api.nvim_win_get_cursor(win)[1] < first then
    pcall(vim.api.nvim_win_set_cursor, win, { first, 0 })
  end
end

---Close the float for this visit of the position (`q`, the page key in it): the focus back to
---the window it came from first. The review stays.
function Page:dismiss()
  self.dismissed = true
  self:pend(false)
  self:back()
  self:close_window()
end

---The page key: no page here, a message; in the float, close it for this visit and go back
---(dismiss()); closed (the key, `q`, `:q`, <C-w>c), open it again, focused; shown, focus it.
function Page:key()
  if self.ended or not self.parts then
    require("duet.util").notify("explanation: no page here")
    return
  end
  local win = self:window()
  if win and vim.api.nvim_get_current_win() == win then
    self:dismiss()
    return
  end
  if not win then
    -- A diagram that failed is rendered again (a renderer installed meanwhile).
    for i, result in pairs(self.results) do
      if result.err then
        self.results[i], self.started[i] = nil, nil
      end
    end
    self:set(self.pos, self.parts, self.name, { focus = true })
    return
  end
  self:focus()
end

---Follow the editor while the explanation runs: wrap and lay the float out again on a resize and
---when the review's tab is entered; set its title again as the focus enters or leaves it;
---forget its window once closed.
function Page:watch()
  local group = vim.api.nvim_create_augroup("duet.review.explain.page." .. self.nth, { clear = true })
  self.group = group
  vim.api.nvim_create_autocmd({ "VimResized", "TabEnter" }, {
    group = group,
    desc = "duet: wrap and lay the explanation's page out again",
    callback = function()
      self:refresh_later()
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: wrap and lay the explanation's page out again",
    callback = function()
      local win = self.win
      for _, resized in ipairs(vim.v.event.windows or {}) do
        if resized ~= win then
          self:refresh_later()
          return
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: mark the explanation page's cut rows again",
    callback = function()
      local win = self.win
      if win and vim.v.event[tostring(win)] then
        self:mark()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    desc = "duet: the explanation's page left",
    callback = function()
      -- Left by another way than q or the page key (which go back first): no window to go back to.
      if self.win and vim.api.nvim_get_current_win() == self.win then
        self.from = nil
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    desc = "duet: the explanation page's title for the focus",
    callback = function()
      -- Any window entered: the float (no page key in its title) or another (the key there).
      self:retitle()
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    desc = "duet: the explanation's page closed",
    callback = function(args)
      -- duet forgets its window before it closes it: this is a close of another's. The user's
      -- own (`:q`, <C-w>c in it) dismisses it for this visit; another (`:only`, a plugin) does not.
      if self.win and tonumber(args.match) == self.win then
        self.dismissed = vim.api.nvim_get_current_win() == self.win
        self.win = nil
      end
    end,
  })
end

---The explanation ended: the float, its buffer and its autocmds go; a render's result coming
---later is dropped.
function Page:close()
  self.ended = true
  self:pend(false)
  if self.group then
    pcall(vim.api.nvim_del_augroup_by_id, self.group)
    self.group = nil
  end
  self:close_window()
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
  self.buf = nil
end

return M
