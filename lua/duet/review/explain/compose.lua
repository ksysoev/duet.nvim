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
--- fenced block opened on a list item's line keeps its fence line as written, bullet included; where
--- that line is hidden, an overlay draws the bullet on the block's first row. Its lines, with
--- markdown on, are moved right together when one starts left of the item's text, so the markdown
--- reads them in the item. A fence line counts as hidden (width 0, not a shown row) only with
--- `hide_fences`, when the loaded highlights query hides it; else it is shown. Each line says which
--- line of the source it comes from (`sources`), so a page wrapped again keeps the reader's line. With
--- markdown off, the text is wrapped the same with its markers shown: no fence is added and the
--- widths are the text's. Pure: no window or buffer.

local M = {}

-- The widest a row of prose is wrapped to: the diff area's width when narrower.
M.PROSE_WIDTH = 90

---Text drawn over a row of the page from a column (0-based, bytes): a list item's bullet on the
---first row of its fenced block, for where the fence line, which has the bullet too, is hidden.
---@class duet.explain.PageOverlay
---@field row integer
---@field col integer
---@field text string
---@field hl string
---@field fence integer the row (0-based) of the block's fence line

---A page's buffer lines and what goes with them.
---@class duet.explain.PageLines
---@field lines string[] the buffer's lines
---@field widths integer[] each line's width as shown (0 for a line hidden: a fence line with markdown on and `hide_fences`)
---@field rows integer how many lines are shown (not hidden)
---@field first integer the first line shown (1-based; 1 without one)
---@field sources string[] by line, the source line it comes from (`<part>:<line>`): the rows wrapped from one line share it
---@field overlays duet.explain.PageOverlay[]
---@field diagram boolean a render plugin may draw a diagram on the page (a mermaid block, with markdown on): wider than `widths` say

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
  if self.opts.markdown and line:lower():find("[`~]%s*mermaid%f[^%w_-]") then
    self.out.diagram = true
  end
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

---How many columns the lines of a fenced block opened on a list item's line, `lines[i]`, move right for
---the least indented one to reach the item's content column `col`: left of it, the markdown would end
---the item, and the block, there.
---@param lines string[]
---@param i integer
---@param col integer
---@param char string the fence's character
---@param length integer the fence's length
---@return integer
local function item_shift(lines, i, col, char, length)
  local least = col
  for k = i + 1, #lines do
    if require("duet.review.markdown").fence_closes(lines[k], char, length) then
      break
    elseif lines[k]:find("%S") then
      least = math.min(least, #lines[k]:match("^ *"))
    end
  end
  return col - least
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
  -- The fenced block open: its indent, and the columns its lines move right (`shift`). With markdown
  -- on, one opened on a list item's line has that item's bullet too, `item` its prefix and `fence` the
  -- row (0-based) of its fence line, until the overlay is made. One in a block quote (`quote`) ends
  -- with it.
  local open ---@type { char: string, length: integer, indent: integer, shift: integer, item?: string, fence?: integer, quote?: boolean }|nil
  -- In a table, from its header row to a line that ends it (ends_table()).
  local in_table = false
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
        self:add_fence(open.item and (" "):rep(open.indent) .. vim.trim(line) or line)
        open = nil
      else
        local blank = not line:find("%S")
        line = blank and line or (" "):rep(open.shift) .. line
        self:add(line, vim.fn.strdisplaywidth(line))
        if open.fence and not blank then
          self.out.overlays[#self.out.overlays + 1] = {
            row = #self.out.lines - 1,
            col = #open.item:match("^ *"),
            text = vim.trim(open.item),
            hl = "@markup.list",
            fence = open.fence,
          }
          open.fence = nil
        end
      end
    elseif in_table or (line:find("|", 1, true) and lines[i + 1] and delimiter_row(lines[i + 1])) then
      in_table = true
      self:add_written(line)
    elseif quote and markdown.fence_open(line:sub(#quote + 1)) then
      -- A fenced block in a block quote: its lines as written, its fence lines as add_fence().
      local char, length = markdown.fence_open(line:sub(#quote + 1))
      open = { char = char or "`", length = length or 3, indent = 0, shift = 0, quote = true }
      self:add_fence(line)
    else
      local char, length, indent = markdown.fence_open(line)
      if char and length and indent then
        open = { char = char, length = length, indent = indent, shift = 0 }
        self:add_fence(line)
        if self.opts.markdown and line:sub(1, indent):find("%S") then
          open.item = line:sub(1, indent)
          open.shift = item_shift(lines, i, indent, char, length)
          open.fence = self:fence_hidden() and #self.out.lines - 1 or nil
        end
      else
        self:add_markdown_line(line)
      end
    end
  end
  if open and not open.quote and self.opts.markdown then
    -- Closed where the part ends, so the next part is not in it (a block quote's ends with it), at
    -- the block's indent: at column 0 it would open another block after a list item's.
    self:add_fence((" "):rep(open.indent) .. open.char:rep(open.length))
  end
end

---The page of `parts` (model.page_parts()): its lines, their widths as shown and the overlays.
---@param parts duet.markdown.Part[]
---@param opts duet.explain.ComposeOpts
---@return duet.explain.PageLines
function M.lines(parts, opts)
  local self = setmetatable({
    opts = opts,
    out = { lines = {}, widths = {}, rows = 0, first = 1, sources = {}, overlays = {}, diagram = false },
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
