---@brief An explanation's page (|duet-explain-pages|): while the overview (not empty) or a text
--- step (no file) is current, the review's diff area shows the position's whole text
--- (duet.review.explain.compose) in place of a file, alone in the new window as an added file is
--- but with no coloring, no diff, scrollbind or folds (the renderer's page, duet.Renderer.page),
--- its winbar the page's name (`Overview`, `Step <g>.<i> · <title>`). Its buffer
--- (`duet://explain-page`) is a markdown buffer (filetype `markdown`; `text` with the markdown off,
--- so no markdown ftplugin, highlighting or render plugin attaches: turned off, in a new buffer
--- shown in place of the old one, which a render plugin stayed attached to), drawn by Neovim's treesitter
--- highlighting ('conceallevel' 2: the markers hidden, the fence lines too where the highlights
--- query as loaded hides them, hides_fences(); else shown) or by a render plugin the user has
--- (render-markdown.nvim, which sets its own 'conceallevel'), each ```mermaid fence's diagram in
--- its place, rendered by duet.diagrams (`rendering…` while pending, the
--- reason and the source of one that failed; a visit renders a failed one again). Prose is
--- wrapped to compose.PROSE_WIDTH, or the width of the window's text when narrower, again on a
--- resize of the editor or of the window; a wider diagram or fenced block is cut, never wrapped:
--- a row cut there shows `→` (DuetDiagramHint) in its last column, a row with text left of the
--- view (scrolled with zl/zh) `←` in its first, drawn again when it scrolls (WinScrolled). The
--- markdown is drawn only when the markdown and markdown_inline parsers are there: else, logged
--- once, as markdown off. The filetype is set (its ftplugins run) away from a terminal window, and
--- the target's keys mapped again after it, so an ftplugin's map (`]]`, `gO`) does not shadow one.
--- Composed again (a render's
--- result, a resize, the option), the page keeps the reader where they are: the line at the top
--- of the view, and the cursor's, stay on the source line they showed (keep()). A position
--- without a page shows its file in the diff in place of the page. A visit that asks for the
--- focus (set()'s `focus`: the overview's when the explanation opens, a step key or <CR> that
--- goes to a page; a click on the panel keeps the panel's) moves it into the page, the cursor on
--- its first line shown; one the page cannot take now (the command-line window open, another tab
--- current) takes it once it can, dropped by any key the user types meanwhile (vim.on_key while
--- the focus is pending). In it, the target's keys are mapped (the explanation's, the review's help,
--- submit and quit, `c`, the next and previous file, the panel, filter and reload keys, `a`/`A`,
--- which say a page cannot be annotated, and <C-o>, which does nothing there). cut(), markers()
--- and keep() are pure.

local M = {}

-- The page's buffer name, its filetype (with the markdown on, and off) and the namespace of its
-- highlights.
local NAME = "duet://explain-page"
local FILETYPE = { on = "markdown", off = "text" }
local ns = vim.api.nvim_create_namespace("duet.explain.page")
-- The namespace of the cut rows' markers (→ and ←).
local marks_ns = vim.api.nvim_create_namespace("duet.explain.page.marks")

---Whether a line of `widths` (the lines' widths as shown) is wider than `width` cells: the page's
---window cuts it.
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

-- A fenced block the query probe of hides_fences() parses.
local FENCE_SAMPLE = "```\nx\n```\n"

---Whether the markdown highlights query as it is loaded now hides a plain fenced block's fence
---lines: a match of it on a sample fence sets `conceal_lines` (Neovim's own query does). A pattern
---disabled since it was loaded (a render plugin's TSQuery:disable_pattern(), for the session)
---matches nothing, so it is read here, not from the query's files. False without the parser or
---the query.
---@return boolean
function M.hides_fences()
  local ok, hides = pcall(function()
    local query = vim.treesitter.query.get("markdown", "highlights")
    if not query then
      return false
    end
    local parser = vim.treesitter.get_string_parser(FENCE_SAMPLE, "markdown")
    local tree = parser:parse()[1]
    for _, match, metadata in query:iter_matches(tree:root(), FENCE_SAMPLE, 0, -1) do
      if metadata.conceal_lines ~= nil then
        return true
      end
      for id in pairs(match) do
        if metadata[id] and metadata[id].conceal_lines ~= nil then
          return true
        end
      end
    end
    return false
  end)
  return ok and hides == true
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

---A key mapped on the page's buffer.
---@class duet.explain.PageKey
---@field lhs string
---@field desc string
---@field run fun()

---What an explanation's page reaches the review through.
---@class duet.explain.PageTarget
---@field show fun(buf: integer, name: string): boolean|nil, string|nil show the page's buffer in the diff area in place of the file shown, its winbar `name`
---@field window fun(): integer|nil the page's window, while the review shows the page
---@field tab fun(): integer|nil the review's tab, nil once the review closed
---@field keys fun(): duet.explain.PageKey[] the keys mapped on the page's buffer

---An explanation's page.
---@class duet.explain.Page
---@field target duet.explain.PageTarget
---@field nth integer the explanation's number, for its augroup
---@field pos integer|nil the position shown
---@field parts duet.markdown.Part[]|nil the page's parts (model.page_parts()); nil: no page here
---@field name string the page's name in its winbar (`Overview`, `Step 1.2 · <title>`)
---@field results table<integer, duet.explain.DiagramResult> its diagrams' results so far, by index (replaced for another position)
---@field started table<integer, true> the renders started for `results`
---@field composed duet.explain.PageLines|nil the lines in the buffer
---@field buf integer|nil the page's buffer
---@field group integer|nil its augroup
---@field ended boolean the explanation ended: nothing more is shown
---@field top? boolean the view goes back to the top once the lines are written in the page's window (another position)
---@field highlighted? boolean treesitter's markdown highlighting runs in the buffer
---@field failed? boolean treesitter's markdown highlighting could not start: the page is drawn as markdown off
---@field retrying? boolean a refresh that failed (the command-line window open) waits for it to close
---@field showing? boolean a show asked for in the command-line window waits for it to close
---@field pending_focus? boolean this visit asked for the focus (set()'s `focus`) and the page has not had it yet: given once it can be, unless a key typed meanwhile dropped it (pend())
---@field typed_ns? integer the namespace of the vim.on_key handler that drops a pending focus, registered while it is pending
local Page = {}
Page.__index = Page
M.Page = Page

---The page of explanation number `nth`, showing nothing yet (set()).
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

---The page's window while the review shows it, nil when it does not.
---@return integer|nil
function Page:window()
  if self.ended then
    return nil
  end
  local win = self.target.window()
  if win and vim.api.nvim_win_is_valid(win) and self.buf and vim.api.nvim_win_get_buf(win) == self.buf then
    return win
  end
  return nil
end

---Map the target's keys on `buf`.
---@param buf integer
function Page:map_keys(buf)
  for _, key in ipairs(self.target.keys()) do
    vim.keymap.set("n", key.lhs, key.run, { buffer = buf, nowait = true, desc = "duet: " .. key.desc })
  end
end

---The page's buffer, made the first time, the target's keys mapped on it.
---@return integer
function Page:buffer()
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    return self.buf
  end
  local buf = require("duet.buf").scratch({ name = NAME })
  self.buf = buf
  self.highlighted, self.failed = false, false
  self:map_keys(buf)
  return buf
end

---Give `buf` the filetype `filetype` when it has another: its ftplugins and FileType autocmds run
---away from a terminal window (a failure in one is logged), then the target's keys are mapped
---again, over any map of the same key an ftplugin set or its undo took away, and the page's
---window, while it shows the page, dressed again (a FileType autocmd may have set its options:
---'wrap', 'spell').
---@param buf integer
---@param filetype string
function Page:set_filetype(buf, filetype)
  if vim.bo[buf].filetype == filetype then
    return
  end
  local ok, err = pcall(require("duet.buf").away_from_terminal, function()
    vim.bo[buf].filetype = filetype
  end)
  if not ok then
    require("duet.log").warn("explain: the page's filetype %s: %s", filetype, err)
  end
  if vim.api.nvim_buf_is_valid(buf) then
    self:map_keys(buf)
  end
  local win = self:window()
  if win then
    self:dress(win)
  end
end

---Replace the page's buffer `old` (filetype markdown) by a new one of filetype text with its lines,
---its keys mapped, shown in its place when the review shows the page (its view kept, its window
---dressed), and wipe `old`: a render plugin attached to `old` stays attached until the buffer goes,
---so the page would still be drawn as markdown. A show that fails keeps `old`, its filetype text.
---@param old integer
function Page:renew(old)
  local win = self:window()
  local view = win and vim.api.nvim_win_call(win, vim.fn.winsaveview) or nil
  local failed = self.failed
  self.buf = nil
  local buf = self:buffer()
  self.failed = failed
  require("duet.buf").set_lines(buf, vim.api.nvim_buf_get_lines(old, 0, -1, false))
  self:set_filetype(buf, FILETYPE.off)
  if win then
    local ok, err = self.target.show(buf, self.name)
    if not ok then
      require("duet.log").warn("explain: the page's new buffer not shown: %s", err)
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
      self.buf = old
      self:set_filetype(old, FILETYPE.off)
      return
    end
    self:dress(win)
    pcall(vim.api.nvim_win_call, win, function()
      vim.fn.winrestview(view)
    end)
  end
  pcall(vim.api.nvim_buf_delete, old, { force = true })
  if vim.api.nvim_buf_is_valid(buf) then
    require("duet.buf").set_unique_name(buf, NAME)
  end
end

---Whether the page is drawn as markdown: review.explain.markdown (read now) is on and treesitter's
---markdown highlighting runs in `buf` (started here, after its filetype is set to `markdown`;
---stopped, the filetype `text`, when the option is off: then in a new buffer, renew(), so read
---self.buf after it). A start that fails (a parser missing) is logged once, and the page drawn as
---markdown off.
---@param buf integer
---@return boolean
function Page:markdown(buf)
  local on = require("duet.config").get().review.explain.markdown == true
  if on and not self.highlighted and not self.failed then
    -- Both parsers first: the markdown one injects markdown_inline, which, missing, would fail in
    -- each redraw rather than here.
    local ok, err = pcall(function()
      for _, lang in ipairs({ "markdown", "markdown_inline" }) do
        local added, why = vim.treesitter.language.add(lang)
        if not added then
          error(("no %s parser: %s"):format(lang, why or "not found"), 0)
        end
      end
    end)
    if not ok then
      self.failed = true
      require("duet.log").warn("explain: the page drawn as plain text: %s", err)
    end
  end
  local want = on and not self.failed
  if not want and vim.bo[buf].filetype == FILETYPE.on then
    self.highlighted = false
    self:renew(buf)
    return false
  end
  self:set_filetype(buf, want and FILETYPE.on or FILETYPE.off)
  if want and not self.highlighted then
    -- Treesitter's highlighter sets a buffer option through the autocmd window. Neovim's markdown
    -- ftplugin may have started it already: started again, the same.
    local ok, err = pcall(require("duet.buf").away_from_terminal, function()
      vim.treesitter.start(buf, "markdown")
    end)
    if ok then
      self.highlighted = true
    else
      self.failed = true
      require("duet.log").warn("explain: the page drawn as plain text: %s", err)
      self:renew(buf)
      return false
    end
  elseif not want and self.highlighted then
    pcall(vim.treesitter.stop, buf)
    self.highlighted = false
  end
  return want and self.highlighted == true
end

---The width of the text of `win`: its width without the number, sign and fold columns.
---@param win integer
---@return integer
local function text_width(win)
  local info = vim.fn.getwininfo(win)[1]
  return math.max(1, (info and info.width or vim.api.nvim_win_get_width(win)) - (info and info.textoff or 0))
end

---The width the page's prose is wrapped to: compose.PROSE_WIDTH, or the width of the text of the
---page's window when narrower (not shown: compose.PROSE_WIDTH).
---@return integer
function Page:prose_width()
  local compose = require("duet.review.explain.compose")
  local win = self:window()
  if not win then
    return compose.PROSE_WIDTH
  end
  return math.min(compose.PROSE_WIDTH, text_width(win))
end

---Set the 'conceallevel' of the page's window `win`: 2 with `markdown`, a higher one a render
---plugin set kept (render-markdown.nvim's 3); 0 without.
---@param win integer
---@param markdown boolean
function M.conceal(win, markdown)
  local wo = vim.wo[win][0]
  if not markdown then
    wo.conceallevel = 0
  elseif wo.conceallevel < 2 then
    wo.conceallevel = 2
  end
end

---Give the page's window its options, in the page's buffer only (a file shown there again has
---its own): no wrap (a wider diagram is cut, scrolled with zl/zh: the prose is wrapped by
---compose), no line numbers, sign or fold column, spell, list or cursor line, and the markdown's
---markers and fence lines hidden, on the cursor's line too (a render plugin sets its own
---'conceallevel' when it draws: not fought).
---@param win integer
function Page:dress(win)
  local wo = vim.wo[win][0]
  wo.wrap = false
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.statuscolumn = ""
  wo.colorcolumn = ""
  wo.spell = false
  wo.list = false
  wo.cursorline = false
  wo.cursorcolumn = false
  M.conceal(win, self.highlighted == true)
  wo.concealcursor = "nc"
end

---Compose the page again (a result, a resize, the option) for the width of its window, and write
---it into its buffer when it changed. While the review shows it, the view's top line and the
---cursor's stay on the source lines they showed (keep()), or go to the top for another position.
---It does not show the page: a file the user showed meanwhile (<Tab>, …) stays.
function Page:refresh()
  if self.ended or not self.parts then
    return
  end
  local markdown = self:markdown(self:buffer())
  -- A new buffer when the markdown went off (renew()).
  local buf = self:buffer()
  local before = self.composed
  local page = require("duet.review.explain.compose").lines(self.parts, {
    width = self:prose_width(),
    markdown = markdown,
    -- Read on each refresh: a render plugin may disable the query's patterns after the first.
    hide_fences = markdown and M.hides_fences(),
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
  if not win then
    return
  end
  M.conceal(win, markdown)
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
  self.top = nil
  self:mark()
end

---Show the page in the diff area (the target's show()), named `self.name`, its window dressed
---(dress()), then compose it for that window's width (refresh()). In the command-line window,
---where no window can change (E11), once it is closed. A failure is shown to the user.
function Page:show()
  if self.ended or not self.parts then
    return
  end
  if vim.fn.getcmdwintype() ~= "" then
    if not self.showing and self.group then
      self.showing = true
      require("duet.terminal.windows").when_cmdwin_closed(self.group, "duet: show the explanation's page", function()
        self.showing = false
        self:show()
      end)
    end
    return
  end
  -- The markdown's highlighting first: dress() hides its markers once it runs.
  self:markdown(self:buffer())
  local buf = self:buffer()
  local ok, err = self.target.show(buf, self.name)
  if not ok then
    require("duet.util").notify(
      require("duet.util").error_line("explanation: the page not shown", err),
      vim.log.levels.ERROR
    )
    return
  end
  local win = self:window()
  if win then
    self:dress(win)
  end
  self:refresh()
  if self.pending_focus then
    self:focus()
  end
end

---Ask for the focus for this visit (`pending` true) or stop asking. While it is asked, a key the
---user types (vim.on_key, `typed` not empty: not one from a mapping) drops it, so a page shown
---after the user acted does not take the focus; the handler only clears the flag (no window
---changes inside on_key) and goes once the focus is given or dropped.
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

---Draw the markers of the cut rows (markers()) for the width and scroll of the page's window, in
---window columns, so they stay put while it scrolls; a failure is logged.
function Page:mark()
  local win = self:window()
  local buf = self.buf
  local page = self.composed
  if not (win and page and buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local ok, err = pcall(function()
    local width = text_width(win)
    -- Scrolled past content that got narrower or a window that got wider: back to its last view.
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

---Show the page `parts` of position `pos`, named `name` in its winbar, in the diff area (show()),
---in place of the file shown; nil parts: no page here (the file the explanation shows next takes
---its place). Another position's page starts at its top and its diagrams' renders start; with
---`opts.visit` (the user went to the position), one that failed is rendered again (a renderer
---installed meanwhile); a result of a position no longer shown is dropped. With `opts.focus`, the page is focused once shown
---(focus()): now, or later in this visit unless the user typed a key meanwhile (pend()); a visit
---without it drops a focus still pending.
---@param pos integer
---@param parts duet.markdown.Part[]|nil
---@param name string
---@param opts? { focus?: boolean, visit?: boolean }
function Page:set(pos, parts, name, opts)
  if self.ended then
    return
  end
  if pos ~= self.pos then
    self.results, self.started = {}, {}
    self.top = true
  end
  self.pos, self.parts, self.name = pos, parts, name
  self:pend(parts ~= nil and (opts and opts.focus) == true)
  if not parts then
    self.composed = nil
    return
  end
  -- A diagram that failed is rendered again on each visit.
  if opts and opts.visit then
    for i, result in pairs(self.results) do
      if result.err then
        self.results[i], self.started[i] = nil, nil
      end
    end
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
  self:show()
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

---Move the focus into the page's window, while the review shows it in the current tab: the
---cursor not on a hidden fence line above the first line shown. A focus pending for the visit
---is given; one that cannot be given now (another tab current) stays pending.
function Page:focus()
  local win = self:window()
  if not win or self.target.tab() ~= vim.api.nvim_get_current_tabpage() or vim.fn.getcmdwintype() ~= "" then
    return
  end
  self:pend(false)
  if vim.api.nvim_get_current_win() ~= win then
    vim.api.nvim_set_current_win(win)
  end
  local first = self.composed and self.composed.first or 1
  if vim.api.nvim_win_get_cursor(win)[1] < first then
    pcall(vim.api.nvim_win_set_cursor, win, { first, 0 })
  end
end

---Follow the editor while the explanation runs: wrap the page again on a resize of the editor or
---of its window, and when the review's tab is entered (where a pending focus is given); mark its
---cut rows again when it scrolls.
function Page:watch()
  local group = vim.api.nvim_create_augroup("duet.review.explain.page." .. self.nth, { clear = true })
  self.group = group
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    desc = "duet: wrap the explanation's page again",
    callback = function()
      self:refresh_later()
    end,
  })
  vim.api.nvim_create_autocmd("TabEnter", {
    group = group,
    desc = "duet: wrap the explanation's page again, focus it",
    callback = function()
      self:refresh_later()
      if self.pending_focus then
        self:focus()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    desc = "duet: wrap the explanation's page again",
    callback = function()
      local win = self:window()
      if win and vim.tbl_contains(vim.v.event.windows or {}, win) then
        self:refresh_later()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    desc = "duet: mark the explanation page's cut rows again",
    callback = function()
      local win = self:window()
      if win and vim.v.event[tostring(win)] then
        self:mark()
      end
    end,
  })
end

---The explanation ended: its buffer and its autocmds go; a render's result coming later is
---dropped.
function Page:close()
  self.ended = true
  self:pend(false)
  if self.group then
    pcall(vim.api.nvim_del_augroup_by_id, self.group)
    self.group = nil
  end
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
  self.buf = nil
end

return M
