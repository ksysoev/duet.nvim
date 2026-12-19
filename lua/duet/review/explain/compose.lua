---@brief The lines of an explanation's page (duet.review.explain.page): the parts of a position's
--- description (duet.review.explain.model.page_parts()) as the markdown source of a buffer, hard
--- wrapped by duet, that Neovim's treesitter markdown highlighting draws with its markers hidden
--- ('conceallevel' 2). duet's own lines (the titles, the position, the context note: the parts
--- without `markdown`) are not markdown: with markdown on they go into a fenced block whose fence
--- lines the runtime query hides, each row in DuetExplainPageHead. The agent's text is wrapped at
--- word boundaries to a width (PROSE_WIDTH at most), each row's width counted as shown (the hidden
--- markers Neovim's query conceals left out, markdown.hidden() with `query`), the white space between two words of a row kept: a list
--- item's further rows under its text, a block quote's after its prefix, a paragraph line's after
--- its indent; a fenced block, a heading, a table (its delimiter row's block, with or without a
--- leading `|`) and a thematic break as written, never wrapped; a word wider than the room on a
--- row of its own, not cut. Tabs are expanded to stops of 4 columns first (markdown.expand_tabs()), so a width does not
--- depend on a window's 'tabstop'. A wrapped row never starts with a word that would change what
--- the line is (`-`, `#`, `1.`, `>`, …): the word before it goes down with it. Each ```mermaid
--- fence of a part with `diagrams` is replaced by its diagram in a fenced block at its place
--- (its indent, under a list item's bullet, which an overlay draws on its first row, as a fence
--- line is hidden): the rendered lines, `rendering…` (DuetDiagramHint) while pending, or the
--- reason (DuetDiagramError) and the Mermaid source of a failure. Each line says which line of
--- the source it comes from (`sources`), so a page wrapped again keeps the reader's line. With
--- markdown off, the text is wrapped the same with its markers shown: no fence is added and the
--- widths are the text's. Pure: no window or buffer.

local M = {}

-- The widest a row of prose is wrapped to: the diff area's width when narrower.
M.PROSE_WIDTH = 90

---A highlight of a page's buffer: its row (0-based), start and end columns (bytes) and group.
---@alias duet.explain.PageHl { [1]: integer, [2]: integer, [3]: integer, [4]: string }

---A diagram's rows in the page: its content's first row (0-based) and how many.
---@class duet.explain.PageBlock
---@field first integer
---@field count integer

---Text drawn over a row of the page from a column (0-based, bytes): a list item's bullet on the
---first row of its diagram, whose fence line, where the bullet is in the source, is hidden.
---@class duet.explain.PageOverlay
---@field row integer
---@field col integer
---@field text string
---@field hl string

---A page's buffer lines and what goes with them.
---@class duet.explain.PageLines
---@field lines string[] the buffer's lines
---@field widths integer[] each line's width as shown (0 for a line hidden: a fence line with markdown on)
---@field rows integer how many lines are shown (not hidden)
---@field first integer the first line shown (1-based; 1 without one)
---@field hls duet.explain.PageHl[]
---@field blocks duet.explain.PageBlock[] by diagram index (sources()'s order)
---@field sources string[] by line, the source line it comes from (`<part>:<line>`): the rows wrapped from one line, or a diagram's lines, share it
---@field overlays duet.explain.PageOverlay[]

---What a diagram's render gave: its lines, or why it failed.
---@class duet.explain.DiagramResult
---@field lines? string[]
---@field err? string

---@class duet.explain.ComposeOpts
---@field width integer the width prose is wrapped to
---@field markdown boolean drawn as markdown (treesitter, markers hidden): fences hide duet's lines
---@field results table<integer, duet.explain.DiagramResult> the diagrams' results so far, by index

---The sources of the ```mermaid fences of the parts with `diagrams`, in order: the page's
---diagrams, by index.
---@param parts duet.markdown.Part[]
---@return string[]
function M.sources(parts)
  local diagrams = require("duet.diagrams")
  local out = {} ---@type string[]
  for _, part in ipairs(parts) do
    if part.diagrams then
      for _, fence in ipairs(diagrams.fences(part.text)) do
        out[#out + 1] = fence.source
      end
    end
  end
  return out
end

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
---@field head { text: string, hl: boolean, source: string }[] duet's rows not added yet (one fenced block with markdown on)
---@field diagram integer the diagrams placed so far
---@field source string the source line of the lines added now (`<part>:<line>`)
---@field list_col integer|nil the content column of the list item the line added now may be in
---@field after_markdown? boolean the last lines added are a part of the agent's markdown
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

---Add a fence line of the agent's: hidden with markdown on, else shown as written.
---@param line string
function Composer:add_fence(line)
  self:add(line, vim.fn.strdisplaywidth(line), self.opts.markdown)
end

---Highlight the last line from byte `from` to its end in `group` (an empty range: none).
---@param from integer
---@param group string
function Composer:hl_last(from, group)
  local out = self.out
  local row = #out.lines - 1
  local line = out.lines[#out.lines]
  if #line > from then
    out.hls[#out.hls + 1] = { row, from, #line, group }
  end
end

---A fence of backticks longer than any run of backticks in `lines`, three at least.
---@param lines string[]
---@return string
local function fence_for(lines)
  local longest = 0
  for _, line in ipairs(lines) do
    for run in line:gmatch("`+") do
      longest = math.max(longest, #run)
    end
  end
  return ("`"):rep(math.max(3, longest + 1))
end

---Add duet's rows waiting (head): with markdown on in a fenced block, whose fences are hidden.
function Composer:flush_head()
  local head = self.head
  if #head == 0 then
    return
  end
  self.head = {}
  if self.opts.markdown and self.after_markdown then
    -- A blank line between the agent's markdown and the fence, so the fence opens a block of its
    -- own (after an HTML block line, `<br>`, it would be in it): the head's own blank rows, else
    -- one added.
    local blank = 0
    while blank < #head and not head[blank + 1].text:find("%S") do
      blank = blank + 1
      self.source = head[blank].source
      self:add("", 0)
    end
    if blank == 0 then
      self.source = head[1].source
      self:add("", 0)
    end
    head = vim.list_slice(head, blank + 1)
    if #head == 0 then
      self.after_markdown = false
      return
    end
  end
  self.after_markdown = false
  local fence ---@type string|nil
  if self.opts.markdown then
    fence = fence_for(vim.tbl_map(function(row)
      return row.text
    end, head))
    self.source = head[1].source
    self:add(fence, 0, true)
  end
  for _, row in ipairs(head) do
    self.source = row.source
    self:add(row.text, vim.fn.strdisplaywidth(row.text))
    if row.hl then
      self:hl_last(0, "DuetExplainPageHead")
    end
  end
  if fence then
    self:add(fence, 0, true)
  end
end

---Add part number `n`, one of duet's own (not markdown): each line plainly wrapped to the width.
---@param n integer
---@param text string
function Composer:add_head(n, text)
  local markdown = require("duet.review.markdown")
  for i, line in ipairs(vim.split(text, "\n", { plain = true })) do
    for _, row in ipairs(require("duet.buf").wrap(markdown.expand_tabs(line), self.opts.width)) do
      self.head[#self.head + 1] = { text = row, hl = row:find("%S") ~= nil, source = ("%d:%d"):format(n, i) }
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

---Add the diagram of index `self.diagram + 1` in place of a ```mermaid fence opened by `line`:
---with markdown on, in a fenced block opened after the fence's prefix (its indent, a list item's
---bullet), its lines under it, so it stays in a list item and the list goes on; with markdown off,
---its first line after the prefix, the others under it.
---@param line string the fence's opening line
---@param source string
function Composer:add_diagram(line, source)
  local markdown = require("duet.review.markdown")
  self.diagram = self.diagram + 1
  local index = self.diagram
  local _, _, _, indent = markdown.fence_open(line)
  local prefix = line:sub(1, indent or 0)
  local spaces = (" "):rep(vim.fn.strdisplaywidth(prefix))
  local result = self.opts.results[index]
  local content = { "rendering…" } ---@type string[]
  local group = "DuetDiagramHint" ---@type string|nil
  local err = false
  local rendered = result and result.lines
  if rendered then
    content, group = rendered, nil
  elseif result then
    local reason = (result.err or "diagrams: failed"):gsub("\n", " ")
    content = vim.list_extend({ reason }, vim.split(source, "\n", { plain = true }))
    group, err = "DuetDiagramError", true
  end
  local on = self.opts.markdown
  local fence ---@type string|nil
  -- The fence's indent: a fence line is hidden, a list item's bullet on it too, so the bullet is
  -- drawn over the first row's indent instead (an overlay).
  local fence_lead = (" "):rep(self:fence_indent(#spaces))
  if on then
    fence = fence_for(content)
    self:add(fence_lead .. fence, 0, true)
  end
  local first = #self.out.lines
  for i, text in ipairs(content) do
    local lead = (i == 1 and not on) and prefix or spaces
    self:add(lead .. text, vim.fn.strdisplaywidth(lead .. text))
    if group and (i == 1 or not err) then
      self:hl_last(#lead, group)
    end
  end
  local overlay = on and bullet_overlay(prefix, first)
  if overlay then
    self.out.overlays[#self.out.overlays + 1] = overlay
  end
  self.out.blocks[index] = { first = first, count = #content }
  if fence then
    self:add(fence_lead .. fence, 0, true)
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

---Follow the list items after `line` (not in a fenced block, nor a diagram's): a list item's sets
---`list_col` to its content's column, a line at column 0 that is no list item ends them; a fence
---(a list item's whose line it replaces too) leaves them.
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

---Add part number `n`, of the agent's markdown: its blank lines at the start and the end left
---out, its fenced blocks and tables as written (a fenced block left open closed at its end with
---markdown on), its diagrams (with `diagrams`) in place of their fences, the rest wrapped.
---@param n integer
---@param part duet.markdown.Part
function Composer:add_markdown(n, part)
  local markdown = require("duet.review.markdown")
  local lines, dropped = markdown.lines_of(part.text)
  lines = vim.tbl_map(markdown.expand_tabs, lines)
  -- The diagrams by the line of their opening fence (of `lines`): their source and closing line.
  local at = {} ---@type table<integer, { source: string, last: integer }>
  if part.diagrams then
    for _, fence in ipairs(require("duet.diagrams").fences(part.text)) do
      at[fence.first - dropped] = { source = fence.source, last = fence.last - dropped }
    end
  end
  -- The fenced block open: with markdown on, one opened on a list item's bullet line is written
  -- at `lead` (fence_indent()), its bullet drawn over its first row (`bullet`); one in a block
  -- quote (`quote`) ends with it.
  local open ---@type { char: string, length: integer, lead?: string, bullet?: string, quote?: boolean }|nil
  -- In a table, from its header row to a line that ends it (ends_table()).
  local in_table = false
  self.list_col = nil
  local i = 1
  while i <= #lines do
    local line = lines[i]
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
        self:add(open.lead and open.lead .. vim.trim(line) or line, vim.fn.strdisplaywidth(line), self.opts.markdown)
        open = nil
      else
        self:add(line, vim.fn.strdisplaywidth(line))
        local overlay = open.bullet and bullet_overlay(open.bullet, #self.out.lines - 1)
        if overlay then
          self.out.overlays[#self.out.overlays + 1] = overlay
          open.bullet = nil
        end
      end
    elseif at[i] then
      self:add_diagram(line, at[i].source)
      i = at[i].last
    elseif in_table or (line:find("|", 1, true) and lines[i + 1] and delimiter_row(lines[i + 1])) then
      in_table = true
      self:add_written(line)
      self:follow_list(line)
    elseif quote and markdown.fence_open(line:sub(#quote + 1)) then
      -- A fenced block in a block quote: its lines as written, its fence lines hidden.
      local char, length = markdown.fence_open(line:sub(#quote + 1))
      open = { char = char or "`", length = length or 3, quote = true }
      self:add_fence(line)
      self:follow_list(line)
    else
      local char, length, _, indent = markdown.fence_open(line)
      local prefix = line:sub(1, indent or 0)
      if char and length and self.opts.markdown and prefix:find("%S") then
        -- On a list item's bullet line: the fence at fence_indent(), the bullet an overlay.
        local lead = (" "):rep(self:fence_indent(vim.fn.strdisplaywidth(prefix)))
        open = { char = char, length = length, lead = lead, bullet = prefix }
        self:add(lead .. line:sub(#prefix + 1), 0, true)
      elseif char and length then
        open = { char = char, length = length }
        self:add_fence(line)
      else
        self:add_markdown_line(line)
      end
      self:follow_list(line)
    end
    i = i + 1
  end
  self.after_markdown = true
  if open and not open.quote and self.opts.markdown then
    -- Closed where the part ends, so the next part is not in it (a block quote's ends with it).
    self:add((open.lead or "") .. open.char:rep(open.length), 0, true)
  end
end

---The page of `parts` (model.page_parts()): its lines, their widths as shown, the highlights and
---each diagram's rows.
---@param parts duet.markdown.Part[]
---@param opts duet.explain.ComposeOpts
---@return duet.explain.PageLines
function M.lines(parts, opts)
  local self = setmetatable({
    opts = opts,
    out = { lines = {}, widths = {}, rows = 0, first = 1, hls = {}, blocks = {}, sources = {}, overlays = {} },
    head = {},
    diagram = 0,
    source = "",
  }, Composer)
  for n, part in ipairs(parts) do
    if part.markdown then
      self:flush_head()
      self:add_markdown(n, part)
    else
      self:add_head(n, part.text)
    end
  end
  self:flush_head()
  return self.out
end

return M
