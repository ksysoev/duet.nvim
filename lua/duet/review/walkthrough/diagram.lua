---@brief A walkthrough's Mermaid diagrams (|duet-walkthrough-diagrams|): while the overview, or a
--- text step (no file) whose text holds ```mermaid fences, is current, a float over the review
--- tab's diff area (the region of its diff windows, not the panel) shows them, rendered by
--- duet.diagrams, stacked in the order written with a rule between them; `rendering…` while a
--- render is pending, the reason (DuetDiagramError) and the source as written for one that
--- failed. It opens without the focus, sized to its content up to that area; a wider diagram
--- widens it to the left, over the panel, its right edge kept, up to the editor's left edge (#602).
--- Its title is `Diagram` or `Diagrams (N)`, with ` · gm, zl/zh scroll` while a line is wider
--- than the float; a row cut there shows `→` (DuetDiagramHint) in its last column, a row with text left of
--- the view (scrolled) `←` in its first, drawn again when it scrolls (WinScrolled). It closes
--- when a position without diagrams becomes current and when the walkthrough ends, shows only in
--- the review's tab, and is laid out again on a resize. The
--- walkthrough's diagram key (|duet-config-review-walkthrough-diagram|, `gm`) moves the focus
--- into it, and from it (or `q`) back to the window it came from; in it, the key hides it for the
--- rest of the walkthrough until the key shows it again. placeholders() (pure) puts a line
--- `[diagram: <first line>] gm` in the description in place of each fence. content(), title(),
--- geometry(), cut() and markers() are pure.

local M = {}

-- The float's buffer name, its filetype and the namespace of its highlights.
local NAME = "duet://diagram"
local FILETYPE = "duet_diagram"
local ns = vim.api.nvim_create_namespace("duet.walkthrough.diagram")
-- The namespace of the cut rows' markers (→ and ←).
local marks_ns = vim.api.nvim_create_namespace("duet.walkthrough.diagram.marks")

---The parts of a description with a placeholder line in place of each ```mermaid fence of the
---parts that carry diagrams (`diagrams`): `[diagram: <the source's first non-blank line,
---trimmed>] <key>` (`[diagram]` for a blank source; no key when `key` is nil), after what comes
---before the fence on its line (its indent, a list item's bullet), drawn in DuetDiagramHint and
---not parsed (the part's `hl_lines`). The placeholder stays in its part, so the text around it
---keeps its block (a list item the fence is indented under, the rest of the list). The other parts
---are given as they are. Also the fences' sources, in order.
---@param parts duet.markdown.Part[]
---@param key string|nil the diagram key (review.walkthrough.diagram), nil: left out
---@return duet.markdown.Part[] parts
---@return string[] sources
function M.placeholders(parts, key)
  local diagrams = require("duet.diagrams")
  local markdown = require("duet.review.markdown")
  local out, sources = {}, {} ---@type duet.markdown.Part[], string[]
  for _, part in ipairs(parts) do
    local fences = part.diagrams and diagrams.fences(part.text) or {}
    if #fences == 0 then
      out[#out + 1] = part
    else
      local lines = vim.split(part.text, "\n", { plain = true })
      local kept, hl_lines = {}, {} ---@type string[], table<integer, string>
      local from = 1
      for _, fence in ipairs(fences) do
        vim.list_extend(kept, lines, from, fence.first - 1)
        local first = fence.source:match("[^\n]*%S[^\n]*")
        local label = first and ("[diagram: %s]"):format(vim.trim(first)) or "[diagram]"
        local _, _, _, indent = markdown.fence_open(lines[fence.first])
        kept[#kept + 1] = lines[fence.first]:sub(1, indent or 0) .. (key and ("%s %s"):format(label, key) or label)
        hl_lines[#kept] = "DuetDiagramHint"
        sources[#sources + 1] = fence.source
        from = fence.last + 1
      end
      vim.list_extend(kept, lines, from, #lines)
      local placed = vim.tbl_extend("force", part, { text = table.concat(kept, "\n"), hl_lines = hl_lines })
      placed.diagrams = nil
      out[#out + 1] = placed
    end
  end
  return out, sources
end

---What a diagram's render gave: its lines, or why it failed.
---@class duet.walkthrough.DiagramResult
---@field lines? string[]
---@field err? string

---A highlight of the float's buffer: its row (0-based) and group, over the whole line.
---@alias duet.walkthrough.DiagramHl { [1]: integer, [2]: string }

---The float's lines: each diagram of `sources` in order, a rule of `─` as wide as the widest
---line (FloatBorder) between two; its rendered lines, `rendering…` while its result (`results`,
---by index) is pending, or the reason (DuetDiagramError) and then the source as written.
---@param sources string[]
---@param results table<integer, duet.walkthrough.DiagramResult>
---@return string[] lines
---@return duet.walkthrough.DiagramHl[] highlights
function M.content(sources, results)
  local blocks = {} ---@type { lines: string[], err?: boolean }[]
  local width = 1
  for i, source in ipairs(sources) do
    local result = results[i]
    local block
    if not result then
      block = { lines = { "rendering…" } }
    elseif result.lines then
      block = { lines = result.lines }
    else
      local reason = (result.err or "diagrams: failed"):gsub("\n", " ")
      block = { lines = vim.list_extend({ reason }, vim.split(source, "\n", { plain = true })), err = true }
    end
    for _, line in ipairs(block.lines) do
      width = math.max(width, vim.fn.strdisplaywidth(line))
    end
    blocks[i] = block
  end
  local lines, hls = {}, {} ---@type string[], duet.walkthrough.DiagramHl[]
  for i, block in ipairs(blocks) do
    if i > 1 then
      lines[#lines + 1] = ("─"):rep(width)
      hls[#hls + 1] = { #lines - 1, "FloatBorder" }
    end
    for j, line in ipairs(block.lines) do
      lines[#lines + 1] = line
      if block.err and j == 1 then
        hls[#hls + 1] = { #lines - 1, "DuetDiagramError" }
      end
    end
  end
  return lines, hls
end

---The float's title: `Diagram`, or `Diagrams (N)` for more than one; with ` · <key>, zl/zh
---scroll` when its content is cut (`cut`): the key focuses the float, where zl/zh scroll it
---(` · zl/zh scroll` without a key).
---@param count integer
---@param cut? boolean a line is wider than the float
---@param key? string the diagram key (review.walkthrough.diagram)
---@return string
function M.title(count, cut, key)
  local title = count > 1 and ("Diagrams (%d)"):format(count) or "Diagram"
  if not cut then
    return title
  end
  return key and ("%s · %s, zl/zh scroll"):format(title, key) or title .. " · zl/zh scroll"
end

---Whether a line of `lines` is wider than `width` cells: the float cuts it.
---@param lines string[]
---@param width integer
---@return boolean
function M.cut(lines, width)
  for _, line in ipairs(lines) do
    if vim.fn.strdisplaywidth(line) > width then
      return true
    end
  end
  return false
end

---A marker of a cut row: its row (0-based) and the side its text goes on, `">"` (past the
---view's right edge) or `"<"` (left of the view).
---@class duet.walkthrough.DiagramMarker
---@field row integer
---@field side "<"|">"

---The markers of `lines` in a view `width` cells wide scrolled `leftcol` cells: `<` for a line
---with text left of the view, `>` for one that goes on past its right edge.
---@param lines string[]
---@param leftcol integer
---@param width integer
---@return duet.walkthrough.DiagramMarker[]
function M.markers(lines, leftcol, width)
  local out = {} ---@type duet.walkthrough.DiagramMarker[]
  for i, line in ipairs(lines) do
    local cells = vim.fn.strdisplaywidth(line)
    if leftcol > 0 and cells > 0 then
      out[#out + 1] = { row = i - 1, side = "<" }
    end
    if cells > leftcol + width then
      out[#out + 1] = { row = i - 1, side = ">" }
    end
  end
  return out
end

---A region of the editor's grid: its top-left cell (0-based) and its size.
---@class duet.walkthrough.Area
---@field row integer
---@field col integer
---@field width integer
---@field height integer

---The columns of the editor's grid the float may widen into: its first (0-based) and how many.
---@class duet.walkthrough.Room
---@field col integer
---@field width integer

---The float's window config over `area` for `lines`: at its top-left, sized to the lines (and the
---title) up to the area with the border (one cell each side), at least 1 by 1; without a border
---(`bordered` false) no title, and the whole area. With `room`, content wider than the area widens
---the float to the left, its right edge kept at the area's, as far as it needs but not past
---`room`'s left edge.
---@param area duet.walkthrough.Area
---@param lines string[]
---@param title string
---@param bordered boolean
---@param room? duet.walkthrough.Room
---@return vim.api.keyset.win_config
function M.geometry(area, lines, title, bordered, room)
  -- Without a border there is no title (Neovim refuses one) and no border cell to leave.
  local edge = bordered and 2 or 0
  local needed = bordered and vim.fn.strdisplaywidth(title) + 2 or 1
  for _, line in ipairs(lines) do
    needed = math.max(needed, vim.fn.strdisplaywidth(line))
  end
  local col = area.col
  local width = math.max(1, math.min(needed, area.width - edge))
  if room and needed > width then
    local right = math.min(area.col + area.width, room.col + room.width)
    col = math.min(area.col, math.max(room.col, right - needed - edge))
    width = math.max(1, math.min(needed, right - col - edge))
  end
  local height = math.max(1, math.min(#lines, area.height - edge))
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
---@class duet.walkthrough.DiffWindows
---@field old? integer
---@field new? integer

---What a walkthrough's diagram float reaches the review through.
---@class duet.walkthrough.DiagramTarget
---@field windows fun(): duet.walkthrough.DiffWindows|nil the diff's windows, nil once the review closed
---@field tab fun(): integer|nil the review's tab
---@field key fun(): string|nil the diagram key, nil when it is left out

---A walkthrough's diagram float.
---@class duet.walkthrough.Diagram
---@field target duet.walkthrough.DiagramTarget
---@field nth integer the walkthrough's number, for its augroup
---@field pos integer|nil the position shown
---@field sources string[] the diagrams of the position shown
---@field results table<integer, duet.walkthrough.DiagramResult> their results so far, by index (replaced for another position)
---@field started table<integer, true> the renders started for `results`
---@field hidden boolean hidden with the diagram key, until it shows the float again
---@field buf integer|nil the float's buffer
---@field win integer|nil the float's window
---@field from integer|nil the window the focus came from into the float
---@field group integer|nil its augroup
---@field ended boolean the walkthrough ended: nothing more is shown
---@field dismissed? boolean its window closed by the user (`:q`, <C-w>c): not opened again until the key or another position
---@field bordered? boolean the float, as opened, has a border (and a title)
---@field retrying? boolean a refresh that failed (the command-line window open) waits for it to close
---@field placing? boolean a place() asked for in the command-line window waits for it to close
local Diagram = {}
Diagram.__index = Diagram
M.Diagram = Diagram

---The diagram float of walkthrough number `nth`, showing nothing yet (set()).
---@param nth integer
---@param target duet.walkthrough.DiagramTarget
---@return duet.walkthrough.Diagram
function Diagram.new(nth, target)
  local self = setmetatable({
    target = target,
    nth = nth,
    sources = {},
    results = {},
    started = {},
    hidden = false,
    ended = false,
  }, Diagram)
  self:watch()
  return self
end

---The float's window, nil when it is not open.
---@return integer|nil
function Diagram:window()
  local win = self.win
  if win and vim.api.nvim_win_is_valid(win) then
    return win
  end
  self.win = nil
  return nil
end

---Close the float's window (its buffer stays).
function Diagram:close_window()
  local win = self:window()
  self.win = nil
  -- Not closed (E11 in the command-line window): still its window.
  if win and not pcall(vim.api.nvim_win_close, win, true) and vim.api.nvim_win_is_valid(win) then
    self.win = win
  end
end

---The diff area: the region of the review tab's diff windows (their winbars included), nil
---without one in the tab.
---@return duet.walkthrough.Area|nil
function Diagram:area()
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
function Diagram:buffer()
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    return self.buf
  end
  local buf = require("duet.buf").scratch({ name = NAME, filetype = FILETYPE })
  self.buf = buf
  local function map(lhs, desc, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  map("q", "back to the window the focus came from", function()
    self:back()
  end)
  local key = self.target.key()
  if key then
    map(key, "hide the walkthrough's diagrams", function()
      self:key()
    end)
  end
  return buf
end

---Write the content into the float's buffer and show it as it should be (place()).
function Diagram:refresh()
  if self.ended or #self.sources == 0 then
    return
  end
  local buf = self:buffer()
  local lines, hls = M.content(self.sources, self.results)
  require("duet.buf").set_lines(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, hl in ipairs(hls) do
    vim.api.nvim_buf_set_extmark(buf, ns, hl[1], 0, { end_col = #lines[hl[1] + 1], hl_group = hl[2] })
  end
  self:place()
end

---Open the float, or lay it out again, over the diff area, while the review's tab is current and
---the position has diagrams not hidden; else close it, or (another tab current) leave it.
function Diagram:place()
  if self.ended then
    return
  end
  -- No window opens, moves or closes from the command-line window (E11): once it is closed.
  if vim.fn.getcmdwintype() ~= "" then
    if not self.placing and self.group then
      self.placing = true
      require("duet.terminal.windows").when_cmdwin_closed(
        self.group,
        "duet: place the walkthrough's diagrams",
        function()
          self.placing = false
          self:place()
        end
      )
    end
    return
  end
  if #self.sources == 0 or self.hidden then
    self:close_window()
    return
  end
  local tab = self.target.tab()
  -- Closed by the user (`:q`, <C-w>c): not opened again until the key or another position.
  if self.dismissed or not tab or tab ~= vim.api.nvim_get_current_tabpage() then
    return
  end
  local area = self:area()
  if not area then
    self:close_window()
    return
  end
  local buf = self:buffer()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local win = self:window()
  if win then
    -- Laid out with the border it was opened with.
    local ok, err = pcall(vim.api.nvim_win_set_config, win, self:config(area, lines, self.bordered ~= false))
    if not ok then
      require("duet.log").warn("walkthrough: the diagrams' float not laid out again: %s", err)
    end
    self:mark()
    return
  end
  local bordered, border = M.border(vim.o.winborder)
  self.bordered = bordered
  local config = self:config(area, lines, bordered)
  config.border = border
  config.focusable = true
  config.style = "minimal"
  config.noautocmd = true
  local ok, opened = pcall(vim.api.nvim_open_win, buf, false, config)
  if not ok then
    require("duet.log").warn("walkthrough: the diagrams' float not opened: %s", opened)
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
  self:mark()
end

---The float's window config over `area` for `lines` (geometry()): it may widen over the whole
---width of the editor; with a border, its title says it scrolls when a line is cut.
---@param area duet.walkthrough.Area
---@param lines string[]
---@param bordered boolean
---@return vim.api.keyset.win_config
function Diagram:config(area, lines, bordered)
  local count = #self.sources
  local config = M.geometry(area, lines, M.title(count), bordered, { col = 0, width = vim.o.columns })
  if bordered and M.cut(lines, config.width) then
    config.title = (" %s "):format(M.title(count, true, self.target.key()))
  end
  return config
end

---Draw the markers of the float's cut rows (markers()) for its width and scroll, in window
---columns, so they stay put while it scrolls; a failure is logged.
function Diagram:mark()
  local win = self:window()
  local buf = self.buf
  if not (win and buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local ok, err = pcall(function()
    local width = vim.api.nvim_win_get_width(win)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- Scrolled past content that got narrower or a float that got wider: back to its last view.
    local widest = 0
    for _, line in ipairs(lines) do
      widest = math.max(widest, vim.fn.strdisplaywidth(line))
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
    for _, marker in ipairs(M.markers(lines, leftcol, width)) do
      local right = marker.side == ">"
      vim.api.nvim_buf_set_extmark(buf, marks_ns, marker.row, 0, {
        virt_text = { { right and "→" or "←", "DuetDiagramHint" } },
        virt_text_pos = "overlay",
        virt_text_win_col = right and width - 1 or 0,
      })
    end
  end)
  if not ok then
    require("duet.log").warn("walkthrough: the diagrams' markers not drawn: %s", err)
  end
end

---Show the diagrams `sources` of position `pos` (none: the float closes). Their renders start;
---a result of a position no longer shown is dropped.
---@param pos integer
---@param sources string[]
function Diagram:set(pos, sources)
  if self.ended then
    return
  end
  if pos ~= self.pos then
    self.results, self.started = {}, {}
    self.dismissed = false
    -- Another position's diagrams start unscrolled.
    local win = self:window()
    if win then
      pcall(vim.api.nvim_win_call, win, function()
        vim.fn.winrestview({ lnum = 1, col = 0, topline = 1, leftcol = 0 })
      end)
    end
  end
  self.pos = pos
  self.sources = sources
  if #sources == 0 then
    self:close_window()
    return
  end
  local results, started = self.results, self.started
  for i, source in ipairs(sources) do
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
end

---refresh() for a render's result, which may come while the command-line window is open, where
---no buffer but its own can change (E11): then again once it is closed. Another failure is
---logged.
function Diagram:refresh_later()
  local ok, err = pcall(self.refresh, self)
  if ok or self.ended then
    return
  end
  if vim.fn.getcmdwintype() == "" or not self.group then
    require("duet.log").warn("walkthrough: the diagrams' float not drawn: %s", err)
    return
  end
  if self.retrying then
    return
  end
  self.retrying = true
  require("duet.terminal.windows").when_cmdwin_closed(self.group, "duet: draw the walkthrough's diagrams", function()
    self.retrying = false
    self:refresh_later()
  end)
end

---Back to the window the focus came from into the float, else a diff window.
function Diagram:back()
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

---The diagram key: no diagram here, a message; in the float, hide it and go back; hidden, show
---it; shown, focus it; else (closed by the user: `:q`, <C-w>c) open it.
function Diagram:key()
  if self.ended or #self.sources == 0 then
    require("duet.util").notify("walkthrough: no diagram here")
    return
  end
  local win = self:window()
  if win and vim.api.nvim_get_current_win() == win then
    self.hidden = true
    self:back()
    self:close_window()
    return
  end
  if self.hidden or not win then
    self.hidden = false
    self.dismissed = false
    -- A diagram that failed is rendered again (a renderer installed meanwhile).
    for i, result in pairs(self.results) do
      if result.err then
        self.results[i], self.started[i] = nil, nil
      end
    end
    self:set(self.pos, self.sources)
    return
  end
  self.from = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(win)
end

---Follow the editor while the walkthrough runs: lay the float out again on a resize and when the
---review's tab is entered; forget its window once closed.
function Diagram:watch()
  local group = vim.api.nvim_create_augroup("duet.review.walkthrough.diagram." .. self.nth, { clear = true })
  self.group = group
  vim.api.nvim_create_autocmd({ "VimResized", "TabEnter" }, {
    group = group,
    desc = "duet: lay the walkthrough's diagrams out again",
    callback = function()
      self:place()
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: lay the walkthrough's diagrams out again",
    callback = function()
      local win = self.win
      for _, resized in ipairs(vim.v.event.windows or {}) do
        if resized ~= win then
          self:place()
          return
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: mark the walkthrough's cut diagram rows again",
    callback = function()
      local win = self.win
      if win and vim.v.event[tostring(win)] then
        self:mark()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    desc = "duet: the walkthrough's diagrams left",
    callback = function()
      -- Left by another way than q or the key (which go back first): no window to go back to.
      if self.win and vim.api.nvim_get_current_win() == self.win then
        self.from = nil
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    desc = "duet: the walkthrough's diagrams closed",
    callback = function(args)
      -- duet forgets its window before it closes it: this is a close of another's. The user's
      -- own (`:q`, <C-w>c in it) dismisses it; another (`:only`, a plugin) does not.
      if self.win and tonumber(args.match) == self.win then
        self.dismissed = vim.api.nvim_get_current_win() == self.win
        self.win = nil
      end
    end,
  })
end

---The walkthrough ended: the float, its buffer and its autocmds go; a render's result coming
---later is dropped.
function Diagram:close()
  self.ended = true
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
