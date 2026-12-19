---@brief Inline markdown in short texts drawn as virtual lines (an explanation step's note, a
--- group's summary): render() gives the rows of some lines wrapped to a width, each a list of
--- runs of text with the highlight of its markdown span, the markers hidden. Spans and hidden
--- markers are those of Neovim's own `markdown_inline` parser and its `highlights` query (bold,
--- italic, code, strikethrough, a link's label; a link's URL hidden). Parsed one line at a time:
--- a list item (`- `, `* `, `+ `, `1. `) keeps its bullet as written, and its rows after the first
--- start under its text; a fenced block (``` or ~~~) is not parsed, fences included, its lines
--- shown as written. Text with no markdown wraps as duet.buf.wrap() does. Pure (render_logged()
--- logs): no window or buffer. It also draws a review's description in the panel and the header
--- (draw_parts()). fence_open() and fence_closes() are shared with duet.diagrams and an
--- explanation's page (duet.review.explain.compose), so they agree on what a fence is; hidden()
--- gives the page the bytes a line's rendering hides.

local M = {}

---A run of text: its text, and its DuetMarkdown* group (nil: the base highlight), or the groups
---of the spans it is in where spans nest, the outermost first (`***both***`: italic, strong).
---@alias duet.markdown.Groups string|string[]|nil
---@alias duet.markdown.Run { [1]: string, [2]: duet.markdown.Groups }

---A row: its runs, at least one.
---@alias duet.markdown.Row duet.markdown.Run[]

---The highlight groups of the spans, each linked by default to the treesitter group of its kind.
M.GROUPS = {
  DuetMarkdownStrong = "@markup.strong",
  DuetMarkdownItalic = "@markup.italic",
  DuetMarkdownCode = "@markup.raw",
  DuetMarkdownLink = "@markup.link.label",
  DuetMarkdownStrike = "@markup.strikethrough",
}

-- The query's captures that give a span its group.
local CAPTURES = {
  ["markup.strong"] = "DuetMarkdownStrong",
  ["markup.italic"] = "DuetMarkdownItalic",
  ["markup.raw"] = "DuetMarkdownCode",
  ["markup.link.label"] = "DuetMarkdownLink",
  ["markup.strikethrough"] = "DuetMarkdownStrike",
}

-- The links drawn as their label alone, and the nodes of a label there.
local LINKS = { inline_link = true, image = true }
local LABELS = { link_text = true, image_description = true }

---Define the DuetMarkdown* groups, as defaults: a user's definition wins.
function M.define_highlights()
  for group, link in pairs(M.GROUPS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---A character of the text shown: its bytes, its groups and its display width.
---@alias duet.markdown.Char { [1]: string, [2]: duet.markdown.Groups, [3]: integer }

---The length of the UTF-8 sequence at byte `i` of `s`: 1 for a byte that starts none (invalid
---UTF-8: a character of its own).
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

---The characters of `runs`, each with its run's groups.
---@param runs duet.markdown.Run[]
---@return duet.markdown.Char[]
local function chars_of(runs)
  local out = {} ---@type duet.markdown.Char[]
  for _, run in ipairs(runs) do
    local text, i = run[1], 1
    while i <= #text do
      local n = sequence_at(text, i)
      local ch = text:sub(i, i + n - 1)
      out[#out + 1] = { ch, run[2], vim.fn.strdisplaywidth(ch) }
      i = i + n
    end
  end
  return out
end

---The display width of `chars`.
---@param chars duet.markdown.Char[]
---@return integer
local function width_of(chars)
  local w = 0
  for _, c in ipairs(chars) do
    w = w + c[3]
  end
  return w
end

---A key of groups, to compare them.
---@param groups duet.markdown.Groups
---@return string
local function key_of(groups)
  if type(groups) == "table" then
    return table.concat(groups, ",")
  end
  return groups or ""
end

---`chars` as runs, the neighbours of one group merged; one empty run for none.
---@param chars duet.markdown.Char[]
---@return duet.markdown.Row
local function runs_of(chars)
  local row = {} ---@type duet.markdown.Row
  -- Each run's characters, joined once (a string grown a character at a time: quadratic).
  local pieces, keys = {}, {} ---@type string[][], string[]
  for _, c in ipairs(chars) do
    local key = key_of(c[2])
    if #row > 0 and keys[#row] == key then
      local list = pieces[#row]
      list[#list + 1] = c[1]
    else
      row[#row + 1] = { "", c[2] }
      pieces[#row], keys[#row] = { c[1] }, key
    end
  end
  for k, run in ipairs(row) do
    run[1] = table.concat(pieces[k])
  end
  if #row == 0 then
    row[1] = { "" }
  end
  return row
end

---The parse of `text` (one line) by the `markdown_inline` parser and its `highlights` query:
---the bytes render hides (1-based), those shown as another text (an entity's character), and the
---spans (0-based byte ranges, end exclusive) with their group.
---@class duet.markdown.Parse
---@field hidden table<integer, true>
---@field shown table<integer, string>
---@field spans { from: integer, to: integer, name: string, n: integer }[]

---Parse `text` (one line): what render hides and highlights.
---@param text string
---@param query_only? boolean only what the highlights query conceals (as treesitter draws it): no override of duet's
---@return duet.markdown.Parse|nil parse
---@return string|nil err
local function parse(text, query_only)
  local ok, added, why = pcall(vim.treesitter.language.add, "markdown_inline")
  if not ok or not added then
    return nil, ("markdown: no markdown_inline parser: %s"):format(tostring(ok and (why or "not found") or added))
  end
  local parsed, result = pcall(function()
    local parser = vim.treesitter.get_string_parser(text, "markdown_inline")
    local tree = parser:parse()[1]
    local query = vim.treesitter.query.get("markdown_inline", "highlights")
    if not (tree and query) then
      error("no tree or no highlights query", 0)
    end
    -- By byte: hidden, shown as another text (an entity's character); the spans.
    local hidden, shown = {}, {} ---@type table<integer, true>, table<integer, string>
    local spans = {} ---@type { from: integer, to: integer, name: string, n: integer }[]
    ---@param from integer
    ---@param to integer
    local function hide(from, to)
      for i = from + 1, to do
        hidden[i] = true
      end
    end
    for id, node, metadata in query:iter_captures(tree:root(), text) do
      local _, from, _, to = node:range()
      local capture = query.captures[id]
      local conceal = metadata.conceal
      if conceal == nil and metadata[id] then
        conceal = metadata[id].conceal
      end
      local parent = node:parent()
      local link = parent and LINKS[parent:type()] and parent or nil
      local name = CAPTURES[capture] ---@type string|nil
      if query_only then
        -- As the query conceals, nothing more (a reference link's brackets hidden, an escape's
        -- backslash shown up to Neovim 0.12, hidden from 0.13).
        name = nil
      elseif capture == "markup.link" then
        -- A link's brackets and URL: hidden for an inline link or image only, below; a
        -- reference or shortcut link (`[1]`, `items[i]`, `- [ ] x`) is shown as written.
        conceal = nil
      elseif capture == "markup.link.label" then
        if link and LABELS[node:type()] then
          -- The label shown, the rest of the link hidden (its URL, its title).
          local _, link_from, _, link_to = link:range()
          hide(link_from, from)
          hide(to, link_to)
        else
          name = nil
        end
      end
      if node:type() == "backslash_escape" and not query_only then
        -- `\*`: the character, without its backslash (Neovim's query does not hide it).
        hide(from, from + 1)
      end
      if conceal ~= nil then
        -- The capture's range with its #offset! (a backslash escape: the backslash alone).
        local range = vim.treesitter.get_range(node, text, metadata[id])
        from, to = range[3], range[6]
      end
      if conceal == "" then
        hide(from, to)
      elseif type(conceal) == "string" then
        -- An entity (`&lt;`): its character in place of its text; `&nbsp;` a no-break space
        -- (U+00A0), which the wrap does not break at.
        hide(from + 1, to)
        shown[from + 1] = text:sub(from + 1, to) == "&nbsp;" and "\194\160" or conceal
      end
      if name then
        spans[#spans + 1] = { from = from, to = to, name = name, n = #spans }
      end
    end
    return { hidden = hidden, shown = shown, spans = spans }
  end)
  if not parsed then
    return nil, ("markdown: %s"):format(tostring(result))
  end
  return result
end

---The bytes of `text` (one line) that its rendering hides, 1-based: the markers of its spans, a
---link's brackets and URL, an escape's backslash, an entity's text but its first byte (shown as
---one character). With `query_only`, those Neovim's treesitter highlighting conceals with the
---highlights query (an explanation's page): no more than its conceals, so a reference or shortcut
---link's brackets are hidden (`items[i]`) and an escape's backslash shown (`\*`). nil and why when
---the markdown_inline parser or its query cannot be used.
---@param text string
---@param query_only? boolean
---@return table<integer, true>|nil hidden
---@return string|nil err
function M.hidden(text, query_only)
  local parsed, err = parse(text, query_only)
  if not parsed then
    return nil, err
  end
  return parsed.hidden
end

---The runs of `text` (one line) as shown: the markers the query conceals left out, each span in
---its group (where spans nest, every enclosing span's, the outermost first).
---@param text string
---@return duet.markdown.Run[]|nil runs
---@return string|nil err
local function inline(text)
  local parsed, err = parse(text)
  if not parsed then
    return nil, err
  end
  local hidden, shown, spans = parsed.hidden, parsed.shown, parsed.spans
  -- The outermost first: the longest, then the first captured.
  table.sort(spans, function(a, b)
    if a.to - a.from ~= b.to - b.from then
      return a.to - a.from > b.to - b.from
    end
    return a.n < b.n
  end)
  -- Each run's pieces, joined once at the end: a string grown a byte at a time is copied each
  -- time, quadratic in a long run.
  local runs, pieces, keys = {}, {}, {} ---@type duet.markdown.Run[], string[][], string[]
  for i = 1, #text do
    if not hidden[i] then
      local groups = {} ---@type string[]
      for _, span in ipairs(spans) do
        if i > span.from and i <= span.to and groups[#groups] ~= span.name then
          groups[#groups + 1] = span.name
        end
      end
      local group = #groups > 1 and groups or groups[1] ---@type duet.markdown.Groups
      local piece = shown[i] or text:sub(i, i)
      local key = key_of(group)
      if #runs > 0 and keys[#runs] == key then
        local list = pieces[#runs]
        list[#list + 1] = piece
      else
        runs[#runs + 1] = { "", group }
        pieces[#runs], keys[#runs] = { piece }, key
      end
    end
  end
  for k, run in ipairs(runs) do
    run[1] = table.concat(pieces[k])
  end
  return runs
end

---Wrap `chars` (a line's text, without its indent) to rows of `room` cells at most, as
---duet.buf.wrap() does: words split at white space, joined by one space (in the group of the
---first white space between them), a word wider than the room cut by characters. The first row
---starts with `first`, the others with `rest` (an indent: runs in the base group).
---@param chars duet.markdown.Char[]
---@param first string
---@param rest string
---@param width integer
---@param out duet.markdown.Row[]
local function wrap(chars, first, rest, width, out)
  local words = {} ---@type { chars: duet.markdown.Char[], gap: duet.markdown.Groups }[]
  local gap ---@type duet.markdown.Groups
  local in_gap = true
  for _, c in ipairs(chars) do
    if c[1]:find("^%s$") then
      if not in_gap then
        in_gap, gap = true, c[2]
      end
    else
      if in_gap then
        words[#words + 1] = { chars = {}, gap = gap }
        in_gap = false
      end
      local word = words[#words].chars
      word[#word + 1] = c
    end
  end
  local rows = {} ---@type duet.markdown.Char[][]
  local cur, cur_width = {}, 0 ---@type duet.markdown.Char[], integer
  local room_first = math.max(width - vim.fn.strdisplaywidth(first), 1)
  local room_rest = math.max(width - vim.fn.strdisplaywidth(rest), 1)
  local function room()
    return #rows == 0 and room_first or room_rest
  end
  for _, word in ipairs(words) do
    local w, w_width = word.chars, width_of(word.chars)
    if w_width > room() then
      if #cur > 0 then
        rows[#rows + 1] = cur
        cur, cur_width = {}, 0
      end
      -- Cut by characters, in one pass: pieces as wide as the room (a character at least),
      -- each a row but the last, which goes on as the word.
      local piece, piece_width = {}, 0 ---@type duet.markdown.Char[], integer
      for _, c in ipairs(w) do
        if #piece > 0 and piece_width + c[3] > room() then
          rows[#rows + 1] = piece
          piece, piece_width = {}, 0
        end
        piece[#piece + 1] = c
        piece_width = piece_width + c[3]
      end
      w = piece
      w_width = width_of(w)
    end
    if #cur == 0 then
      cur, cur_width = w, w_width
    elseif cur_width + 1 + w_width <= room() then
      cur[#cur + 1] = { " ", word.gap, 1 }
      vim.list_extend(cur, w)
      cur_width = cur_width + 1 + w_width
    else
      rows[#rows + 1] = cur
      cur, cur_width = w, w_width
    end
  end
  -- Empty after a cut (a character wider than the room) when the line has rows already.
  if #cur > 0 or #rows == 0 then
    rows[#rows + 1] = cur
  end
  for i, row in ipairs(rows) do
    local lead = i == 1 and first or rest
    local runs = runs_of(row)
    if lead ~= "" then
      if runs[1][2] == nil then
        runs[1][1] = lead .. runs[1][1]
      else
        table.insert(runs, 1, { lead })
      end
    end
    out[#out + 1] = runs
  end
end

---The fence at the start of `line` (after its spaces): its character, its length, its info
---string (trimmed) and its column (the spaces before it), or nil.
---@param line string
---@return string|nil char
---@return integer|nil length
---@return string|nil info
---@return integer|nil indent
local function fence_at(line)
  local lead, fence, info = line:match("^(%s*)(```+)(.*)$")
  -- A backtick in the info string: not a fence (CommonMark), e.g. ```code``` a code span.
  if fence and info:find("`", 1, true) then
    return nil
  end
  if not fence then
    lead, fence, info = line:match("^(%s*)(~~~+)(.*)$")
  end
  if fence then
    return fence:sub(1, 1), #fence, vim.trim(info), #lead
  end
  return nil
end

---The fence `line` opens a fenced block with, also after a list item's bullet (`- ```lua`): its
---character, its length, its info string (trimmed: ```` ```mermaid ```` gives "mermaid") and its
---indent (the bytes before the fence, a list item's bullet included: the leading spaces a line of
---the block may drop), or nil.
---@param line string
---@return string|nil char
---@return integer|nil length
---@return string|nil info
---@return integer|nil indent
function M.fence_open(line)
  local char, length, info, indent = fence_at(line)
  if char then
    return char, length, info, indent
  end
  local bullet, item = line:match("^(%s*[-*+]%s+)(.*)$")
  if not bullet then
    bullet, item = line:match("^(%s*%d+%.%s+)(.*)$")
  end
  if item then
    char, length, info, indent = fence_at(item)
    if char then
      return char, length, info, #bullet + indent
    end
  end
  return nil
end

---Whether `line` closes a block opened by `length` times `char` (M.fence_open()'s first two
---values): the same character, at least as many, nothing else but white space.
---@param line string
---@param char string
---@param length integer
---@return boolean
function M.fence_closes(line, char, length)
  local fence = line:match("^%s*(" .. vim.pesc(char) .. "+)%s*$")
  return fence ~= nil and #fence >= length
end

-- The tab stops of a fenced block's lines: every TABSTOP columns.
local TABSTOP = 4

---`text` with each tab as the spaces up to the next tab stop (TABSTOP), from its display column.
---@param text string
---@return string
function M.expand_tabs(text)
  if not text:find("\t", 1, true) then
    return text
  end
  local parts, col = {}, 0
  for piece, tab in text:gmatch("([^\t]*)(\t?)") do
    parts[#parts + 1] = piece
    col = col + vim.fn.strdisplaywidth(piece)
    if tab ~= "" then
      local n = TABSTOP - col % TABSTOP
      parts[#parts + 1] = (" "):rep(n)
      col = col + n
    end
  end
  return table.concat(parts)
end

---Add a line of a fenced block to `out` as written, its white space kept (a diagram keeps its
---layout), tabs expanded to stops of TABSTOP columns, trailing blanks dropped; one wider than
---`width` cut into rows of `width` cells, its white space kept too.
---@param line string
---@param width integer
---@param out duet.markdown.Row[]
local function add_verbatim(line, width, out)
  local text = M.expand_tabs((line:gsub("%s+$", "")))
  if vim.fn.strdisplaywidth(text) <= width then
    out[#out + 1] = { { text } }
    return
  end
  -- One pass over its characters: each row as many as fit, at least one (a character wider than
  -- the width).
  local row, row_width, i = {}, 0, 1
  while i <= #text do
    local n = sequence_at(text, i)
    local char = text:sub(i, i + n - 1)
    local w = vim.fn.strdisplaywidth(char)
    if #row > 0 and row_width + w > width then
      out[#out + 1] = { { table.concat(row) } }
      row, row_width = {}, 0
    end
    row[#row + 1] = char
    row_width = row_width + w
    i = i + n
  end
  out[#out + 1] = { { table.concat(row) } }
end

---The rows of `lines` wrapped to `width` cells, the inline markdown of each line drawn: its
---markers hidden, its spans in their DuetMarkdown* group (run[2]; nil: the base). A list item's
---bullet is shown as written and its rows after the first are indented under its text; a line's
---own indent is kept on each of its rows; a fenced block is not parsed, its lines as written (cut
---into rows when wider than `width`). nil and why when the markdown_inline parser or its query
---cannot be used.
---@param lines string[]
---@param width integer
---@return duet.markdown.Row[]|nil rows
---@return string|nil err
function M.render(lines, width)
  local out = {} ---@type duet.markdown.Row[]
  local fence_char, fence_len ---@type string|nil, integer|nil
  for _, line in ipairs(lines) do
    if fence_char and fence_len then
      if M.fence_closes(line, fence_char, fence_len) then
        fence_char, fence_len = nil, nil
      end
      add_verbatim(line, width, out)
    elseif M.fence_open(line) then
      fence_char, fence_len = M.fence_open(line)
      add_verbatim(line, width, out)
    elseif not line:find("%S") then
      out[#out + 1] = { { "" } }
    else
      local indent = line:match("^%s*")
      local lead = (" "):rep(vim.fn.strdisplaywidth(indent))
      local bullet = line:match("^%s*([-*+]%s+)%S") or line:match("^%s*(%d+%.%s+)%S")
      local first, rest = lead, lead
      if bullet then
        local hang = (" "):rep(vim.fn.strdisplaywidth(indent .. bullet))
        if width - #hang >= 1 then
          -- The bullet's white space (a tab) as spaces of its display width.
          local marker = bullet:match("^%S+")
          first, rest = lead .. marker .. (" "):rep(#hang - #lead - #marker), hang
        else
          bullet = nil
        end
      end
      local text = line:sub(#indent + (bullet and #bullet or 0) + 1)
      local runs, err = inline(text)
      if not runs then
        return nil, err
      end
      wrap(chars_of(runs), first, rest, width, out)
    end
  end
  return out
end

---The lines of a text to render(), as written (their indent is the markdown's: a list's
---nesting, a fenced block), its blank lines at the start and the end left out; and how many
---were left out at the start.
---@param text string
---@return string[] lines
---@return integer dropped
function M.lines_of(text)
  local lines = vim.split(text, "\n", { plain = true })
  local dropped = 0
  while lines[dropped + 1] and not lines[dropped + 1]:find("%S") do
    dropped = dropped + 1
  end
  if dropped > 0 then
    lines = vim.list_slice(lines, dropped + 1)
  end
  while lines[#lines] and not lines[#lines]:find("%S") do
    lines[#lines] = nil
  end
  return lines, dropped
end

---A span of a buffer line: its row (0-based, of the lines to_lines() gives), its byte columns
---(start, end), its group and its depth (1; 2 in a span nested in another, …: drawn over it).
---@alias duet.markdown.Span { [1]: integer, [2]: integer, [3]: integer, [4]: string, [5]: integer }

---A part of a text drawn in a buffer (draw_parts()): its markdown drawn, or as written.
---@class duet.markdown.Part
---@field text string
---@field markdown boolean
---@field diagrams? boolean its ```mermaid fences are an explanation's diagrams (the overview, a
---text step's body): the explanation's page shows each rendered in its place

---The text of `rows` as buffer lines, and their spans for extmarks: each run's groups, the
---outermost first.
---@param rows duet.markdown.Row[]
---@return string[] lines
---@return duet.markdown.Span[] spans
function M.to_lines(rows)
  local lines, spans = {}, {} ---@type string[], duet.markdown.Span[]
  for i, row in ipairs(rows) do
    local parts, col = {}, 0
    for _, run in ipairs(row) do
      local groups = run[2]
      if type(groups) == "string" then
        groups = { groups }
      end
      for depth, group in ipairs(#run[1] > 0 and groups or {}) do
        spans[#spans + 1] = { i - 1, col, col + #run[1], group, depth }
      end
      parts[#parts + 1] = run[1]
      col = col + #run[1]
    end
    lines[i] = table.concat(parts)
  end
  return lines, spans
end

-- A failure of render_logged() was logged: once only, as every rendering would fail alike.
local failed = false

---render(), its failure logged the first time only: nil then, and the caller draws the lines as
---plain text.
---@param lines string[]
---@param width integer
---@return duet.markdown.Row[]|nil
function M.render_logged(lines, width)
  local rows, err = M.render(lines, width)
  if not rows and not failed then
    failed = true
    require("duet.log").warn("markdown: drawn as plain text: %s", err)
  end
  return rows
end

---`parts` as drawn with their markdown `on` or not: off, a copy of each with `markdown` false.
---@param parts duet.markdown.Part[]
---@param on boolean
---@return duet.markdown.Part[]
function M.with_markdown(parts, on)
  if on then
    return parts
  end
  return vim.tbl_map(function(part)
    return vim.tbl_extend("force", part, { markdown = false })
  end, parts)
end

---The buffer lines of `parts`, one after the other, and the spans of their markdown: a part with
---`markdown` rendered on its own (render_logged(): its blank lines at the start and the end left
---out, a fence that it leaves open closed at its end), wrapped to `width`; a part without, or one
---whose rendering failed, line by line through `plain` (a line's rows).
---@param parts duet.markdown.Part[]
---@param width integer
---@param plain fun(line: string): string[]
---@return string[] lines
---@return duet.markdown.Span[] spans rows of `lines`
function M.draw_parts(parts, width, plain)
  local lines, spans = {}, {} ---@type string[], duet.markdown.Span[]
  for _, part in ipairs(parts) do
    local rows ---@type duet.markdown.Row[]|nil
    if part.markdown then
      rows = M.render_logged((M.lines_of(part.text)), width)
    end
    if rows then
      local texts, part_spans = M.to_lines(rows)
      for _, span in ipairs(part_spans) do
        span[1] = span[1] + #lines
        spans[#spans + 1] = span
      end
      vim.list_extend(lines, texts)
    else
      for _, line in ipairs(vim.split(part.text, "\n", { plain = true })) do
        vim.list_extend(lines, plain(line))
      end
    end
  end
  return lines, spans
end

return M
