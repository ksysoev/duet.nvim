---@brief The question popup: duet's own float that asks the agent's questions (duet.ask.Question)
--- one at a time and gives their answers (duet.ask.Answer[]), or nil when the user dismisses it.
--- It shows the current question's header and progress in its title (` Header  2/3 `), the
--- question, the options with their descriptions, a row to type an answer of one's own, and the
--- keys. Placed by duet.ask.place over the anchor its owner gives (the agent's terminal window,
--- or the editor), and placed again whenever the window layout changes; entering another tab
--- moves it into that tab (Popup:follow_tab()), and its window closed from elsewhere opens it
--- again in the current tab (Popup:reopen()). While another window has the focus, its border's
--- footer says how to get back (FOOTER: `:Duet question`, which calls Popup:focus()); the footer
--- goes once the popup (or its input) is the current window. Typing opens a one-line
--- input float over the free-text row. A key guard (`guard_ms`) ignores typed keys for a moment
--- after the popup opens while the user was typing. With `on_hand_back` (a question the agent's
--- own question tool asked, through a hook), `t` hands it back: the popup closes and the agent
--- shows its own dialog. See |duet-ask-popup|.

local place = require("duet.ask.place")

---@class duet.ask.PopupOpts
---@field questions duet.ask.Question[]
---@field guard_ms? integer ignore typed keys for this long after opening (0 or nil: none)
---@field anchor fun(): duet.ask.Anchor where the popup goes, asked again on each layout change
---@field on_done fun(answers: duet.ask.Answer[]|nil) the answers, or nil when dismissed; not called after close()
---@field on_hand_back? fun() the user hands the question back to the agent's own dialog (`t`, shown in the
---  key help only with it); not called after close(), and on_done is not called then

---@class duet.ask.Popup
---@field questions duet.ask.Question[]
---@field index integer the question shown
---@field answers duet.ask.Answer[] the answers of the questions before it
---@field cursor integer the choice the cursor is on: an option, or #options + 1 (type)
---@field toggled table<integer, boolean> the options picked of a multi-select question
---@field rows integer[] the first row (0-based) of each choice in the buffer
---@field buf integer
---@field win integer
---@field input_win? integer the input float, while the user types
---@field closed boolean
---@field package prev_win integer the window the popup took the focus from
---@field package augroup integer
---@field package anchor fun(): duet.ask.Anchor
---@field package on_done fun(answers: duet.ask.Answer[]|nil)
---@field package on_hand_back? fun()
---@field package height integer the rows of text the buffer has
---@field package width? integer the width the text was wrapped to
---@field package guard_until? number typed keys are ignored until this hrtime
---@field package guard_ns? integer
---@field package guard_poll? duet.Poll
local Popup = {}
Popup.__index = Popup

-- The popups opened so far: each buffer's name has its number.
local count = 0

-- The group each highlight group links to.
local HL_LINKS = {
  DuetAskQuestion = "Title",
  DuetAskOption = "Normal",
  DuetAskPicked = "Special",
  DuetAskDescription = "Comment",
  DuetAskKeys = "NonText",
  DuetAskInput = "CursorLine",
}

local NS = vim.api.nvim_create_namespace("duet.ask")

-- The free-text row's text.
local TYPE_LABEL = "Type your own answer…"

-- The border's footer while another window has the focus.
local FOOTER = " :Duet question to answer "

local function define_highlights()
  for group, link in pairs(HL_LINKS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---The editor as the popup's anchor: its columns and the lines above the command line.
---@return duet.ask.Anchor
local function editor_anchor()
  return { columns = vim.o.columns, lines = math.max(1, vim.o.lines - vim.o.cmdheight) }
end

---The current question.
---@return duet.ask.Question
function Popup:question()
  return self.questions[self.index]
end

---The title: the header, and the progress with more than one question.
---@return string
function Popup:title()
  local header = self:question().header:gsub("\n", " ")
  if #self.questions == 1 then
    return (" %s "):format(header)
  end
  return (" %s  %d/%d "):format(header, self.index, #self.questions)
end

---The key help of the current question.
---@return string
function Popup:keys_help()
  local n = #self:question().options + 1
  local parts
  if self:question().multi_select then
    parts = { "j/k move", "<Space> toggle", "<CR> confirm", ("1-%d toggle"):format(n - 1), "i type" }
  else
    parts = { "j/k move", "<CR> pick", ("1-%d pick"):format(n), "i type" }
  end
  if self.index > 1 then
    parts[#parts + 1] = "<BS> back"
  end
  if self.on_hand_back then
    parts[#parts + 1] = "t agent's dialog"
  end
  parts[#parts + 1] = "<Esc> dismiss"
  return table.concat(parts, " · ")
end

---The lines of the current question for `width` cells, their highlights and the first row of
---each choice.
---@param width integer
---@return string[] lines
---@return { [1]: integer, [2]: integer, [3]: integer, [4]: string }[] hls row, start col, end col, group
---@return integer[] rows
function Popup:render_lines(width)
  local wrap = require("duet.buf").wrap
  local question = self:question()
  local lines, hls, rows = {}, {}, {}
  ---@param text string
  ---@param group string
  ---@param first string the first row's prefix
  ---@param indent string the other rows' prefix
  local function add(text, group, first, indent)
    local room = math.max(1, width - vim.fn.strdisplaywidth(first))
    for i, piece in ipairs(wrap(text, room)) do
      local prefix = i == 1 and first or indent
      lines[#lines + 1] = prefix .. piece
      hls[#hls + 1] = { #lines - 1, #prefix, #prefix + #piece, group }
    end
  end
  add(question.question, "DuetAskQuestion", " ", " ")
  lines[#lines + 1] = ""
  for i, option in ipairs(question.options) do
    local prefix = ("  %d. "):format(i)
    if question.multi_select then
      prefix = prefix .. (self.toggled[i] and "[x] " or "[ ] ")
    end
    local indent = (" "):rep(vim.fn.strdisplaywidth(prefix))
    rows[i] = #lines
    add(option.label, self.toggled[i] and "DuetAskPicked" or "DuetAskOption", prefix, indent)
    if option.description then
      add(option.description, "DuetAskDescription", indent, indent)
    end
  end
  rows[#question.options + 1] = #lines
  add(TYPE_LABEL, "DuetAskOption", ("  %d. "):format(#question.options + 1), "     ")
  lines[#lines + 1] = ""
  add(self:keys_help(), "DuetAskKeys", " ", " ")
  return lines, hls, rows
end

---Where the popup goes now: the owner's anchor, or the editor when that is a window that is
---closing or gone.
---@param closing? integer a window that is closing
---@return duet.ask.Anchor
function Popup:current_anchor(closing)
  local anchor = self.anchor()
  if anchor.win and (anchor.win == closing or not vim.api.nvim_win_is_valid(anchor.win)) then
    anchor = editor_anchor()
  end
  return anchor
end

---Draw the current question for the popup's width, place the popup and put the cursor on its
---choice.
---@param closing? integer a window that is closing: not an anchor any more
function Popup:render(closing)
  local width = place.width(self:current_anchor(closing))
  local lines, hls, rows = self:render_lines(width)
  self.rows = rows
  self.height = #lines
  self.width = width
  require("duet.buf").set_lines(self.buf, lines)
  vim.api.nvim_buf_clear_namespace(self.buf, NS, 0, -1)
  for _, hl in ipairs(hls) do
    vim.hl.range(self.buf, NS, hl[4], { hl[1], hl[2] }, { hl[1], hl[3] })
  end
  self:place(closing)
  self:move_to(self.cursor)
end

---Whether the popup or its input is the current window.
---@return boolean
function Popup:focused()
  local current = vim.api.nvim_get_current_win()
  return current == self.win or (self.input_win ~= nil and current == self.input_win)
end

---The nvim_open_win() config of the popup's window over `anchor`, for its content now: the
---footer says how to get back while it is not `focused` (an empty footer clears one).
---@param anchor duet.ask.Anchor
---@param focused boolean the popup or its input is the current window
---@return vim.api.keyset.win_config
function Popup:open_config(anchor, focused)
  local config = place.config(anchor, self.height or 1)
  config.title, config.title_pos, config.zindex = self:title(), "center", 60
  if focused then
    config.footer = ""
  else
    config.footer, config.footer_pos = FOOTER, "center"
  end
  return config
end

---Open the popup's window on its buffer in the current tab, focused.
---@param anchor duet.ask.Anchor
function Popup:open_win(anchor)
  self.win = vim.api.nvim_open_win(self.buf, true, self:open_config(anchor, true))
  vim.wo[self.win].cursorline = true
  vim.wo[self.win].wrap = false
  -- <C-o>, :edit or :buffer in the popup would put another buffer in it and wipe the question.
  vim.wo[self.win].winfixbuf = true
end

---Move the popup into the current tab when it is in another one: a new window on its buffer
---there, focused, on the same question and choice (an open input closes: back to the options),
---then the old window closes without dismissing. The focus goes back to the window it was in
---here when the popup closes.
function Popup:follow_tab()
  if self.closed or not vim.api.nvim_win_is_valid(self.win) then
    return
  end
  if vim.api.nvim_win_get_tabpage(self.win) == vim.api.nvim_get_current_tabpage() then
    return
  end
  self:close_input()
  local old = self.win
  self.prev_win = vim.api.nvim_get_current_win()
  local ok, err = pcall(self.open_win, self, self:current_anchor())
  if not ok then
    require("duet.log").warn("ask: cannot move the question popup to this tab: %s", err)
    return
  end
  -- self.win is the new window now: the old one's WinClosed does not dismiss.
  pcall(vim.api.nvim_win_close, old, true)
  self:render()
end

---Open the popup again in the current tab after its window was closed from elsewhere (its tab
---closed, `:only` in another window): focused, in Normal mode, on the same question and choice
---(an open input is gone: back to the options). Dismissed when it cannot.
function Popup:reopen()
  if self.closed or vim.api.nvim_win_is_valid(self.win) then
    return
  end
  if not vim.api.nvim_buf_is_valid(self.buf) then
    self:finish(nil)
    return
  end
  self.input_win = nil
  local first = vim.api.nvim_get_mode().mode:sub(1, 1)
  if first == "t" or first == "i" or first == "R" then
    vim.cmd.stopinsert()
  end
  self.prev_win = vim.api.nvim_get_current_win()
  local ok, err = pcall(self.open_win, self, self:current_anchor())
  vim.bo[self.buf].bufhidden = "wipe"
  if not ok then
    require("duet.log").warn("ask: cannot open the question popup again: %s", err)
    self:finish(nil)
    return
  end
  self:render()
end

---Put the focus back in the popup (`:Duet question`), on its question and choice, in Normal
---mode (Terminal, Insert and Replace mode left first); closing it then puts the focus back in
---the window it was focused from. Its window gone or in another tab: opened again here
---(reopen(), follow_tab()). Already focused (or its input): nothing changes.
---@return boolean focused false when the popup is closed
function Popup:focus()
  if self.closed then
    return false
  end
  local here = vim.api.nvim_win_is_valid(self.win)
    and vim.api.nvim_win_get_tabpage(self.win) == vim.api.nvim_get_current_tabpage()
  if here and self:focused() then
    return true
  end
  -- Also from <C-o> in Insert mode (`niI`, `niR`, `niV`) or <C-\><C-o> in Terminal mode
  -- (`ntT`): Insert mode would come back in the popup once the command is done.
  local mode = vim.api.nvim_get_mode().mode
  if mode:match("^[itR]") or mode:match("^ni") or mode == "ntT" then
    vim.cmd.stopinsert()
  end
  if not vim.api.nvim_win_is_valid(self.win) then
    self:reopen()
    return not self.closed
  end
  if not here then
    self:follow_tab()
    return not self.closed
  end
  self.prev_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(self.win)
  self:place()
  self:move_to(self.cursor)
  return true
end

---Place the popup (and the input float) for the anchor and the content now. Skipped while the
---popup is in another tab than the current one (entering a tab moves it: follow_tab()).
---@param closing? integer a window that is closing: not an anchor any more
function Popup:place(closing)
  if self.closed or not vim.api.nvim_win_is_valid(self.win) then
    return
  end
  if vim.api.nvim_win_get_tabpage(self.win) ~= vim.api.nvim_get_current_tabpage() then
    return
  end
  local anchor = self:current_anchor(closing)
  if self.width and place.width(anchor) ~= self.width then
    -- Another width: the text wraps again (render() places it).
    self:render(closing)
    return
  end
  local config = self:open_config(anchor, self:focused())
  local ok, err = pcall(vim.api.nvim_win_set_config, self.win, config)
  if not ok then
    require("duet.log").warn("ask: cannot place the question popup: %s", err)
  end
  self:place_input()
end

---The window config of the input float over the free-text row, as the popup shows it now.
---@return vim.api.keyset.win_config
function Popup:input_config()
  local free = #self:question().options + 1
  local top = vim.fn.line("w0", self.win)
  local height = vim.api.nvim_win_get_height(self.win)
  local row = math.min(math.max(0, self.rows[free] - (top - 1)), height - 1)
  local col = #("  %d. "):format(free)
  local width = math.max(1, vim.api.nvim_win_get_width(self.win) - col)
  return {
    relative = "win",
    win = self.win,
    row = row,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = "none",
    zindex = 61,
  }
end

---Place the input float again, if it is open.
function Popup:place_input()
  if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
    pcall(vim.api.nvim_win_set_config, self.input_win, self:input_config())
  end
end

---Put the cursor on choice `i` (clamped).
---@param i integer
function Popup:move_to(i)
  local n = #self:question().options + 1
  self.cursor = math.max(1, math.min(i, n))
  if vim.api.nvim_win_is_valid(self.win) then
    pcall(vim.api.nvim_win_set_cursor, self.win, { self.rows[self.cursor] + 1, 0 })
  end
end

---The choice whose rows hold the buffer's row `row` (1-based).
---@param row integer
---@return integer
function Popup:choice_at(row)
  local choice = 1
  for i, first in ipairs(self.rows) do
    if first + 1 <= row then
      choice = i
    end
  end
  return choice
end

---Answer the current question with `answer`: the next question, or the end.
---@param answer duet.ask.Answer
function Popup:answer(answer)
  self.answers[self.index] = answer
  if self.index >= #self.questions then
    self:finish(self.answers)
    return
  end
  self.index = self.index + 1
  self.cursor, self.toggled = 1, {}
  self:render()
end

---Back to the previous question, its answer forgotten.
function Popup:back()
  if self.index <= 1 then
    return
  end
  self.index = self.index - 1
  self.answers[self.index] = nil
  self.cursor, self.toggled = 1, {}
  self:render()
end

---The labels picked of a multi-select question, in the options' order.
---@return string[]
function Popup:picked()
  local labels = {}
  for i, option in ipairs(self:question().options) do
    if self.toggled[i] then
      labels[#labels + 1] = option.label
    end
  end
  return labels
end

---Pick choice `i`: a single-select option answers; a multi-select one toggles; the free-text
---row opens the input.
---@param i integer
function Popup:pick(i)
  local question = self:question()
  if i == #question.options + 1 then
    self:type_answer()
    return
  end
  local option = question.options[i]
  if not option then
    return
  end
  if question.multi_select then
    self.toggled[i] = not self.toggled[i] or nil
    self.cursor = i
    self:render()
    return
  end
  self:answer({ labels = { option.label } })
end

---`<CR>`: the free-text row types; a single-select option is picked; a multi-select question
---is answered with the options toggled (none toggled: the one under the cursor).
function Popup:confirm()
  local question = self:question()
  if self.cursor == #question.options + 1 then
    self:type_answer()
    return
  end
  if not question.multi_select then
    self:pick(self.cursor)
    return
  end
  if next(self.toggled) == nil then
    self.toggled[self.cursor] = true
  end
  self:answer({ labels = self:picked() })
end

---Close the input float, if it is open; the focus back on the popup when it was in the input.
function Popup:close_input()
  local win = self.input_win
  self.input_win = nil
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local was_current = vim.api.nvim_get_current_win() == win
  if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" and was_current then
    vim.cmd.stopinsert()
  end
  pcall(vim.api.nvim_win_close, win, true)
  if was_current and not self.closed and vim.api.nvim_win_is_valid(self.win) then
    vim.api.nvim_set_current_win(self.win)
  end
end

---Open the input float over the free-text row, in Insert mode: `<CR>` answers with the text
---typed (empty: back to the options), `<Esc>` goes back to the options.
function Popup:type_answer()
  if self.input_win and vim.api.nvim_win_is_valid(self.input_win) then
    vim.api.nvim_set_current_win(self.input_win)
    return
  end
  self:move_to(#self:question().options + 1)
  local buf = require("duet.buf").scratch({
    name = vim.api.nvim_buf_get_name(self.buf) .. "/input",
    bufhidden = "wipe",
    modifiable = true,
    filetype = "duet_ask_input",
  })
  local win = vim.api.nvim_open_win(buf, true, self:input_config())
  self.input_win = win
  vim.wo[win].winhighlight = "Normal:DuetAskInput"
  vim.wo[win].wrap = false
  vim.wo[win].winfixbuf = true
  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    self:close_input()
    if text ~= "" and not self.closed then
      self:answer({ text = text })
    end
  end
  local function cancel()
    self:close_input()
  end
  local map = function(mode, lhs, fn)
    vim.keymap.set(mode, lhs, fn, { buffer = buf, nowait = true, desc = "duet: the question's answer" })
  end
  map({ "i", "n" }, "<CR>", submit)
  map({ "i", "n" }, "<Esc>", cancel)
  map("n", "q", cancel)
  vim.api.nvim_create_autocmd("WinLeave", {
    group = self.augroup,
    buffer = buf,
    once = true,
    desc = "duet: the question's input closes when the user leaves it",
    callback = function()
      vim.schedule(function()
        if self.input_win == win then
          self:close_input()
        end
      end)
    end,
  })
  vim.cmd.startinsert({ bang = true })
end

---The key maps of the popup's buffer.
function Popup:map_keys()
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = self.buf, nowait = true, desc = "duet: " .. desc })
  end
  local function down()
    self:move_to(self.cursor % (#self:question().options + 1) + 1)
  end
  local function up()
    local n = #self:question().options + 1
    self:move_to((self.cursor - 2) % n + 1)
  end
  for _, lhs in ipairs({ "j", "<Down>", "<Tab>" }) do
    map(lhs, down, "the next choice")
  end
  for _, lhs in ipairs({ "k", "<Up>", "<S-Tab>" }) do
    map(lhs, up, "the previous choice")
  end
  for i = 1, 9 do
    map(tostring(i), function()
      self:pick(i)
    end, "pick a choice")
  end
  map("<CR>", function()
    self:confirm()
  end, "pick or confirm")
  map("<Space>", function()
    if self:question().multi_select and self.cursor <= #self:question().options then
      self:pick(self.cursor)
    else
      self:confirm()
    end
  end, "toggle")
  for _, lhs in ipairs({ "i", "a" }) do
    map(lhs, function()
      self:type_answer()
    end, "type an answer")
  end
  map("<BS>", function()
    self:back()
  end, "the previous question")
  for _, lhs in ipairs({ "<Esc>", "q" }) do
    map(lhs, function()
      self:finish(nil)
    end, "dismiss the question")
  end
  if self.on_hand_back then
    map("t", function()
      self:hand_back()
    end, "hand the question back to the agent's dialog")
  end
end

---The autocmds: the cursor stays on a choice; a layout change places the popup again, and so
---does entering a window (the footer follows the focus); the popup's window closed from inside it dismisses it, closed from elsewhere opens it again.
function Popup:autocmds()
  local group = self.augroup
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = self.buf,
    desc = "duet: the question's cursor on a choice",
    callback = function()
      if vim.api.nvim_get_current_win() ~= self.win then
        return
      end
      local row = vim.api.nvim_win_get_cursor(self.win)[1]
      local choice = self:choice_at(row)
      if self.rows[choice] + 1 ~= row or self.cursor ~= choice then
        self:move_to(choice)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized", "WinNew", "BufWinEnter", "BufWinLeave" }, {
    group = group,
    desc = "duet: the question popup follows the layout",
    callback = function()
      vim.schedule(function()
        self:place()
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    desc = "duet: the question popup's footer follows the focus",
    callback = function()
      vim.schedule(function()
        self:place()
      end)
    end,
  })
  vim.api.nvim_create_autocmd("TabEnter", {
    group = group,
    desc = "duet: the question popup follows the current tab",
    callback = function()
      vim.schedule(function()
        self:follow_tab()
        self:place()
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    desc = "duet: the question popup follows the layout",
    callback = function(args)
      if self.closed then
        return
      end
      local win = tonumber(args.match)
      if win == self.win then
        local current = vim.api.nvim_get_current_win()
        if current == self.win or current == self.input_win then
          -- Closed by the user from inside it (`:q`): dismissed.
          vim.schedule(function()
            self:finish(nil)
          end)
          return
        end
        -- Closed from elsewhere (its tab closed, `:only`): the buffer stays, and the popup
        -- opens again in the current tab.
        if vim.api.nvim_buf_is_valid(self.buf) then
          vim.bo[self.buf].bufhidden = "hide"
        end
        vim.schedule(function()
          self:reopen()
        end)
        return
      end
      if win == self.input_win then
        self.input_win = nil
        return
      end
      -- The anchor may go: placed over the editor before it does (a float relative to it would
      -- go with it), and again once it has gone.
      self:place(win)
      vim.schedule(function()
        self:place()
      end)
    end,
  })
end

---Whether the key guard lasts.
---@return boolean
function Popup:guarding()
  return not self.closed and self.guard_until ~= nil and vim.uv.hrtime() < self.guard_until
end

---Ignore every key typed while the popup (or its input) is the current window, for `ms` from
---now, with one notice: the keys may be meant for the window the popup took the focus from. A
---key a typed one maps to is ignored with it. The guard ends after `ms` and on close().
---@param ms integer
function Popup:start_guard(ms)
  local util = require("duet.util")
  self.guard_until = vim.uv.hrtime() + ms * 1e6
  local noticed = false
  local draining = false
  self.guard_ns = vim.on_key(function(_, typed)
    if not self:guarding() then
      return nil
    end
    local current = vim.api.nvim_get_current_win()
    if current ~= self.win and current ~= self.input_win then
      return nil
    end
    if typed == "" and not draining then
      return nil
    end
    if not draining then
      draining = true
      vim.schedule(function()
        draining = false
      end)
    end
    if not noticed then
      noticed = true
      -- Not from inside on_key: notify may draw.
      vim.schedule(function()
        util.notify("ask: keys ignored for a moment: the question opened while you were typing")
      end)
    end
    return ""
  end)
  self.guard_poll = util.poll(nil, function()
    return not self:guarding()
  end, function()
    self:stop_guard()
  end, { later = true, name = "ask: key guard" })
end

---End the key guard, if any. Idempotent.
function Popup:stop_guard()
  if self.guard_ns then
    vim.on_key(nil, self.guard_ns)
    self.guard_ns = nil
  end
  if self.guard_poll then
    self.guard_poll:cancel()
    self.guard_poll = nil
  end
end

---End with `answers` (nil: dismissed): close, then on_done. At most once.
---@param answers duet.ask.Answer[]|nil
function Popup:finish(answers)
  if self.closed then
    return
  end
  local on_done = self.on_done
  self:close()
  on_done(answers)
end

---Hand the question back to the agent's own dialog: close, then on_hand_back (on_done is not
---called). At most once, and only with on_hand_back.
function Popup:hand_back()
  local on_hand_back = self.on_hand_back
  if self.closed or not on_hand_back then
    return
  end
  self:close()
  on_hand_back()
end

---Close the popup and its input, without an answer (on_done is not called); the focus goes back
---to the window it came from, when that is in the current tab. Idempotent.
function Popup:close()
  if self.closed then
    return
  end
  self.closed = true
  self:stop_guard()
  if self.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  end
  local current = vim.api.nvim_get_current_win()
  local focused = current == self.win or current == self.input_win
  if focused and vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.cmd.stopinsert()
  end
  -- Not ipairs(): the input window is mostly nil, which would end the loop before the popup's.
  for _, win in
    ipairs(vim.tbl_filter(function(w)
      return w ~= nil
    end, { self.input_win, self.win }))
  do
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  self.input_win = nil
  if self.buf and vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
  local prev = self.prev_win
  if
    focused
    and vim.api.nvim_win_is_valid(prev)
    and vim.api.nvim_win_get_tabpage(prev) == vim.api.nvim_get_current_tabpage()
  then
    pcall(vim.api.nvim_set_current_win, prev)
  end
end

---Open the popup on the first question, focused (Normal mode is the caller's: it leaves
---Terminal and Insert mode first). Nil and the error when it cannot open (nothing is left
---open).
---@param opts duet.ask.PopupOpts
---@return duet.ask.Popup|nil popup
---@return string|nil err
function Popup.new(opts)
  assert(opts.questions and #opts.questions > 0, "ask.popup: no questions")
  define_highlights()
  count = count + 1
  local self = setmetatable({
    questions = opts.questions,
    index = 1,
    answers = {},
    cursor = 1,
    toggled = {},
    rows = {},
    closed = false,
    prev_win = vim.api.nvim_get_current_win(),
    anchor = opts.anchor,
    on_done = opts.on_done,
    on_hand_back = opts.on_hand_back,
    height = 1,
  }, Popup)
  local ok, err = pcall(function()
    self.buf = require("duet.buf").scratch({
      name = ("duet://ask/%d"):format(count),
      bufhidden = "wipe",
      filetype = "duet_ask",
    })
    self.augroup = vim.api.nvim_create_augroup(("duet.ask.%d"):format(count), { clear = true })
    self:open_win(self.anchor())
    self:map_keys()
    self:render()
    self:autocmds()
  end)
  if not ok then
    self:close()
    return nil, require("duet.util").error_line("ask: cannot open the question", err)
  end
  if (opts.guard_ms or 0) > 0 then
    self:start_guard(opts.guard_ms)
  end
  return self
end

return { Popup = Popup }
