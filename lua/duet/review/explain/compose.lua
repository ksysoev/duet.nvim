---@brief The lines of an explanation's page (duet.review.explain.page): the parts of a position's
--- page (duet.review.explain.model.page_parts(): duet's head and the agent's text, all markdown, and
--- the blank lines between them) as the markdown source of a buffer, hard wrapped by duet, that
--- Neovim's treesitter markdown highlighting (or a render plugin) draws with its markers hidden
--- ('conceallevel' 2). A part without `markdown` is added line by line, each wrapped plainly to the
--- width. The agent's text is wrapped at
--- word boundaries to a width (PROSE_WIDTH at most), each row's width counted as shown (the hidden
--- markers Neovim's query conceals left out, markdown.hidden() with `query`), the white space between two words of a row kept: a list
--- item's further rows under its text, a block quote's after its prefix, a paragraph line's after
--- its indent; a fenced block, a heading, a table (its delimiter row's block, with or without a
--- leading `|`) and a thematic break as written, never wrapped; a word wider than the room on a
--- row of its own, not cut. Tabs are expanded to stops of 4 columns first (markdown.expand_tabs()), so a width does not
--- depend on a window's 'tabstop'. A wrapped row never starts with a word that would change what
--- the line is (`-`, `#`, `1.`, `>`, …): the word before it goes down with it. A diagram is a fenced
--- block like any other: its source, the info string `mermaid` kept, for a render plugin to draw. A
--- fenced block opened on a list item's line keeps its bullet: an overlay draws it on the block's
--- first row when the fence line is hidden, and a diagram's fence line keeps it as written too, for
--- a render plugin to show; a fence line shown keeps it as written. A fence line
--- counts as hidden (width 0, not a shown row) only with `hide_fences`, when the loaded highlights
--- query hides it; else it is shown. Each line says which line of
--- the source it comes from (`sources`), so a page wrapped again keeps the reader's line. With
--- markdown off, the text is wrapped the same with its markers shown: no fence is added and the
--- widths are the text's. Pure: no window or buffer.

local M = {}

-- The widest a row of prose is wrapped to: the diff area's width when narrower.
M.PROSE_WIDTH = 90

---Text drawn over a row of the page from a column (0-based, bytes): a list item's bullet on the
---first row of its fenced block, whose fence line, where the bullet is in the source, is hidden.
---@class duet.explain.PageOverlay
---@field row integer
---@field col integer
---@field text string
---@field hl string
---@field fence? integer the row (0-based) of the block's fence line when it has the bullet too (a diagram's): the overlay is for where that line is hidden

---A page's buffer lines and what goes with them.
---@class duet.explain.PageLines
---@field lines string[] the buffer's lines
---@field widths integer[] each line's width as shown (0 for a line hidden: a fence line with markdown on and `hide_fences`)
---@field rows integer how many lines are shown (not hidden)
---@field first integer the first line shown (1-based; 1 without one)
---@field sources string[] by line, the source line it comes from (`<part>:<line>`): the rows wrapped from one line share it
---@field overlays duet.explain.PageOverlay[]

---@class duet.explain.ComposeOpts
---@field width integer the width prose is wrapped to
---@field markdown boolean drawn as markdown (treesitter, markers hidden)
---@field hide_fences? boolean the highlighting hides fence lines (the loaded highlights query does): they count as hidden

-- The words a wrapped row must not start with: each would make the row another block (a list
-- item, a heading, a quote, a thematic break or setext underline, a fence, HTML, a table row).
local STARTERS = { "^#+$", "^[-+*]$", "^%d+[.)]$", "^>", "^[-_*=]+$", "^```", "^~~~", "^<", "^|" }

---Whether `word` would start another block at the start of a row.
---@param word string
---@return boolean
local function starter(word)
  for _, pattern in ipairs(STARTERS) do
    if word:find(pattern) then
      return not (pattern == "^#+$" and #word > 6)
    end
  end
  return false
end

---The length of the UTF-8 sequence at byte `i` of `s` (1 for a byte that starts none).
---@param s string
---@param i integer
---@return integer
local function sequence_at(s, i)
  local b = s:byte(i)
  local n = b < 0x80 and 1
    or b >= 0xC2 and b <= 0xDF and 2
    or b >= 0xE0 and b <= 0xEF and 3
    or b >= 0xF0 and b <= 0xF4 and 4
    or 1
  for j = i + 1, i + n - 1 do
    local c = s:byte(j)
    if not c or c < 0x80 or c > 0xBF then
      return 1
    end
  end
  return n
end

---The width shown of bytes `from` to `to` of `text`, the bytes of `hidden` left out.
---@param text string
---@param from integer
---@param to integer
---@param hidden table<integer, true>|nil
---@return integer
local function shown_width(text, from, to, hidden)
  local piece = text:sub(from, to)
  if not hidden or not next(hidden) then
    return vim.fn.strdisplaywidth(piece)
  end
  local width, i = 0, from
  while i <= to do
    local n = sequence_at(text, i)
    if not hidden[i] then
      width = width + vim.fn.strdisplaywidth(text:sub(i, i + n - 1))
    end
    i = i + n
  end
  return width
end

---The page being made.
---@class duet.explain.Composer
---@field opts duet.explain.ComposeOpts
---@field out duet.explain.PageLines
---@field source string the source line of the lines added now (`<part>:<line>`)
---@field list_col integer|nil the content column of the list item the line added now may be in
local Composer = {}
Composer.__index = Composer

---Add a line.
---@param line string
---@param width integer its width as shown
---@param hidden? boolean a line the markdown hides (a fence line)
function Composer:add(line, width, hidden)
  local out = self.out
  out.lines[#out.lines + 1] = line
  out.widths[#out.lines] = hidden and 0 or width
  out.sources[#out.lines] = self.source
  if not hidden then
    out.rows = out.rows + 1
    if out.rows == 1 then
      out.first = #out.lines
    end
  end
end

---Whether a fence line is hidden: with markdown on, where the highlighting hides fence lines.
---@return boolean
function Composer:fence_hidden()
  return self.opts.markdown and self.opts.hide_fences == true
end

---Add a fence line: hidden where fence_hidden(), else shown as written.
---@param line string
function Composer:add_fence(line)
  self:add(line, vim.fn.strdisplaywidth(line), self:fence_hidden())
end

---Add part number `n`, not markdown (a blank line between two parts): each line wrapped plainly
---to the width, no fence, no highlight.
---@param n integer
---@param text string
function Composer:add_plain(n, text)
  local markdown = require("duet.review.markdown")
  for i, line in ipairs(vim.split(text, "\n", { plain = true })) do
    self.source = ("%d:%d"):format(n, i)
    for _, row in ipairs(require("duet.buf").wrap(markdown.expand_tabs(line), self.opts.width)) do
      self:add(row, vim.fn.strdisplaywidth(row))
    end
  end
end

---The indent (cells) of a fence that replaces a list item's bullet line whose content starts at
---`width`, for the markdown to read it as a fence: `width` when the list item before it holds it
---(`list_col`, less than 4 more), else as near as the markdown reads a fence (3 cells past that
---item's content, or 3 without one), so it is not an indented code block.
---@param width integer
---@return integer
function Composer:fence_indent(width)
  local col = self.list_col
  if col and width < col + 4 then
    return width
  end
  return math.min(width, (col or 0) + 3)
end

---The overlay of the bullet in `prefix` (a fence's prefix, a list item's bullet in it) on row
---`row`, nil without a bullet.
---@param prefix string
---@param row integer
---@return duet.explain.PageOverlay|nil
local function bullet_overlay(prefix, row)
  local at = prefix:find("%S")
  if not at then
    return nil
  end
  return { row = row, col = vim.fn.strdisplaywidth(prefix:sub(1, at - 1)), text = vim.trim(prefix), hl = "@markup.list" }
end

---Add a line as written, its width as shown (with markdown on, its inline markers left out).
---@param line string
function Composer:add_written(line)
  local hidden = self.opts.markdown and require("duet.review.markdown").hidden(line, true) or nil
  self:add(line, shown_width(line, 1, #line, hidden))
end

---Add a line of prose wrapped to the width: its first row starts with `first`, the others with
---`rest`; `text` the line's text after its lead.
---@param first string
---@param rest string
---@param text string
function Composer:add_wrapped(first, rest, text)
  local hidden = self.opts.markdown and require("duet.review.markdown").hidden(text, true) or nil
  -- Each word with the white space before it (`gap`), kept between two words of a row: a code
  -- span's run of spaces stays. A row's first word drops its gap.
  local words = {} ---@type { text: string, width: integer, gap: string }[]
  local last = 0
  local from, to = text:find("%S+")
  while from and to do
    words[#words + 1] = {
      text = text:sub(from, to),
      width = shown_width(text, from, to, hidden),
      gap = text:sub(last + 1, from - 1),
    }
    last = to
    from, to = text:find("%S+", to + 1)
  end
  local room = math.max(1, self.opts.width - vim.fn.strdisplaywidth(rest))
  local rows = { {} } ---@type { text: string, width: integer, gap: string }[][]
  ---@param row { text: string, width: integer, gap: string }[]
  ---@return integer
  local function width_of(row)
    local w = 0
    for k, word in ipairs(row) do
      w = w + word.width + (k > 1 and vim.fn.strdisplaywidth(word.gap) or 0)
    end
    return w
  end
  for _, word in ipairs(words) do
    local row = rows[#rows]
    if #row == 0 or width_of(row) + vim.fn.strdisplaywidth(word.gap) + word.width <= room then
      row[#row + 1] = word
    else
      -- A new row, unless it would start with a word that makes it another block: then the
      -- words before it go down with it, while the row keeps one; else it stays on this row.
      local moved = 0
      local ok = not starter(word.text)
      while not ok and #row - moved > 1 do
        moved = moved + 1
        ok = not starter(row[#row - moved + 1].text)
      end
      if ok then
        local new = {} ---@type { text: string, width: integer, gap: string }[]
        for k = #row - moved + 1, #row do
          new[#new + 1] = row[k]
        end
        for _ = 1, moved do
          row[#row] = nil
        end
        new[#new + 1] = word
        rows[#rows + 1] = new
      else
        row[#row + 1] = word
      end
    end
  end
  for i, row in ipairs(rows) do
    local lead = i == 1 and first or rest
    local texts = {} ---@type string[]
    for k, word in ipairs(row) do
      texts[#texts + 1] = (k > 1 and word.gap or "") .. word.text
    end
    local line = lead .. table.concat(texts)
    self:add(line, vim.fn.strdisplaywidth(lead) + width_of(row))
  end
end

---Add a line of the agent's markdown (not in a fenced block).
---@param line string
function Composer:add_markdown_line(line)
  if not line:find("%S") then
    self:add("", 0)
    return
  end
  -- A heading, a table row, a thematic break or a setext underline: as written.
  if line:find("^%s*#+%s") or line:find("^%s*#+$") or line:find("^%s*|") or line:find("^%s*[-*_=][-*_= ]*$") then
    self:add_written(line)
    return
  end
  local bullet = line:match("^(%s*[-*+]%s+)%S") or line:match("^(%s*%d+[.)]%s+)%S")
  if bullet then
    self:add_wrapped(bullet, (" "):rep(vim.fn.strdisplaywidth(bullet)), line:sub(#bullet + 1))
    return
  end
  local quote = line:match("^%s*[> ]*>%s?")
  if quote then
    self:add_wrapped(quote, quote, line:sub(#quote + 1))
    return
  end
  local indent = line:match("^%s*")
  local lead = (" "):rep(vim.fn.strdisplaywidth(indent))
  self:add_wrapped(lead, lead, line:sub(#indent + 1))
end

---Whether `line` is a table's delimiter row (`---|:-:`, `| --- | --- |`): cells of dashes, with
---an optional colon at each end, between pipes (a leading and a trailing one optional).
---@param line string
---@return boolean
local function delimiter_row(line)
  if not line:find("|", 1, true) then
    return false
  end
  local inner = vim.trim(line):gsub("^|", ""):gsub("|$", "")
  for _, cell in ipairs(vim.split(inner, "|", { plain = true })) do
    if not vim.trim(cell):find("^:?%-+:?$") then
      return false
    end
  end
  return true
end

---Follow the list items after `line` (not in a fenced block): a list item's sets
---`list_col` to its content's column, a line at column 0 that is no list item ends them; a fence
---line leaves them.
---@param line string
function Composer:follow_list(line)
  if require("duet.review.markdown").fence_open(line) then
    return
  end
  local bullet = line:match("^(%s*[-*+]%s+)%S") or line:match("^(%s*%d+[.)]%s+)%S")
  if bullet then
    self.list_col = vim.fn.strdisplaywidth(bullet)
  elseif line:find("^%S") then
    self.list_col = nil
  end
end

---Whether `line` ends a table: a blank line, or a line that starts another block (a fence, a
---heading, a list item, a block quote), as GFM reads it.
---@param line string
---@return boolean
local function ends_table(line)
  return not line:find("%S")
    or require("duet.review.markdown").fence_open(line) ~= nil
    or line:find("^%s*#+%s") ~= nil
    or line:find("^%s*#+$") ~= nil
    or line:find("^%s*[-*+]%s+%S") ~= nil
    or line:find("^%s*%d+[.)]%s+%S") ~= nil
    or line:find("^%s*>") ~= nil
end

---Whether the fence line `lines[i]` opens a diagram on a list item's line and each line of the block,
---up to its closing fence (`length` times `char`), is indented to the item's content column `col`: the
---markdown reads the block as written, bullet included.
---@param lines string[]
---@param i integer
---@param col integer
---@param char string
---@param length integer
---@return boolean
local function diagram_in_item(lines, i, col, char, length)
  if not lines[i]:sub(col + 1):lower():find("^%p+%s*mermaid%f[^%w_-]") then
    return false
  end
  for k = i + 1, #lines do
    local line = lines[k]
    if require("duet.review.markdown").fence_closes(line, char, length) then
      return true
    elseif line:find("%S") and #line:match("^ *") < col then
      return false
    end
  end
  return true
end

---Add part number `n`, of the agent's markdown: its blank lines at the start and the end left
---out, its fenced blocks and tables as written (a fenced block left open closed at its end with
---markdown on), the rest wrapped.
---@param n integer
---@param part duet.markdown.Part
function Composer:add_markdown(n, part)
  local markdown = require("duet.review.markdown")
  local lines = markdown.lines_of(part.text)
  lines = vim.tbl_map(markdown.expand_tabs, lines)
  -- The fenced block open: with markdown on, one opened on a list item's bullet line is written
  -- at `lead` (fence_indent()), its bullet drawn over its first row (`bullet`), a diagram's as
  -- written (its fence line's row `fence`, `lead` its closing fence's indent); one in a block
  -- quote (`quote`) ends with it.
  local open ---@type { char: string, length: integer, lead?: string, bullet?: string, fence?: integer, quote?: boolean, close?: string }|nil
  -- In a table, from its header row to a line that ends it (ends_table()).
  local in_table = false
  self.list_col = nil
  for i, line in ipairs(lines) do
    self.source = ("%d:%d"):format(n, i)
    if in_table and ends_table(line) then
      in_table = false
    end
    if open and open.quote and not line:find("^%s*>") then
      open = nil
    end
    local quote = line:match("^(%s*>[%s>]*)")
    if open then
      if markdown.fence_closes(open.quote and line:sub(#(quote or "") + 1) or line, open.char, open.length) then
        self:add_fence(open.lead and open.lead .. vim.trim(line) or line)
        open = nil
      else
        self:add(line, vim.fn.strdisplaywidth(line))
        local overlay = open.bullet and bullet_overlay(open.bullet, #self.out.lines - 1)
        if overlay and line:find("^" .. (" "):rep(overlay.col + #overlay.text)) then
          overlay.fence = open.fence
          self.out.overlays[#self.out.overlays + 1] = overlay
          open.bullet = nil
        elseif line:find("%S") then
          -- Text where the bullet goes (a block not indented under its item): the text stays.
          open.bullet = nil
        end
      end
    elseif in_table or (line:find("|", 1, true) and lines[i + 1] and delimiter_row(lines[i + 1])) then
      in_table = true
      self:add_written(line)
      self:follow_list(line)
    elseif quote and markdown.fence_open(line:sub(#quote + 1)) then
      -- A fenced block in a block quote: its lines as written, its fence lines as add_fence().
      local char, length = markdown.fence_open(line:sub(#quote + 1))
      open = { char = char or "`", length = length or 3, quote = true }
      self:add_fence(line)
      self:follow_list(line)
    else
      local char, length, indent = markdown.fence_open(line)
      local prefix = line:sub(1, indent or 0)
      if char and length and self:fence_hidden() and prefix:find("%S") then
        -- On a list item's bullet line, the fence line hidden: the fence at fence_indent(), the
        -- bullet an overlay (a fence line shown keeps its bullet as written).
        if diagram_in_item(lines, i, #prefix, char, length) then
          -- A diagram's fence line keeps its bullet as written too: a render plugin that draws the
          -- diagram shows the bullet from it, and may hide the row the overlay is on.
          open = { char = char, length = length, lead = (" "):rep(#prefix), bullet = prefix }
          self:add_fence(line)
          open.fence = #self.out.lines - 1
        else
          local lead = (" "):rep(self:fence_indent(vim.fn.strdisplaywidth(prefix)))
          open = { char = char, length = length, lead = lead, bullet = prefix }
          self:add_fence(lead .. line:sub(#prefix + 1))
        end
      elseif char and length then
        -- Left open, closed at its own indent (a list item's content column), not at column 0,
        -- where it would open another block.
        open = { char = char, length = length, close = (" "):rep(vim.fn.strdisplaywidth(prefix)) }
        self:add_fence(line)
      else
        self:add_markdown_line(line)
      end
      self:follow_list(line)
    end
  end
  if open and not open.quote and self.opts.markdown then
    -- Closed where the part ends, so the next part is not in it (a block quote's ends with it).
    self:add_fence((open.lead or open.close or "") .. open.char:rep(open.length))
  end
end

---The page of `parts` (model.page_parts()): its lines, their widths as shown and the overlays.
---@param parts duet.markdown.Part[]
---@param opts duet.explain.ComposeOpts
---@return duet.explain.PageLines
function M.lines(parts, opts)
  local self = setmetatable({
    opts = opts,
    out = { lines = {}, widths = {}, rows = 0, first = 1, sources = {}, overlays = {} },
    source = "",
  }, Composer)
  for n, part in ipairs(parts) do
    if part.markdown then
      self:add_markdown(n, part)
    else
      self:add_plain(n, part.text)
    end
  end
  return self.out
end

return M
