-- The manual's model: doc/duet.txt (vimdoc) parsed with Neovim's vimdoc tree-sitter parser and
-- cut into sections (one per numbered `====` heading), each a list of blocks made of inline runs.
-- Pure: a string in, a table out. Used by scripts/site.lua; tested by tests/test_site.lua.
--
-- The tree gives what each row is (a heading, a list item, a code block and its rows) and the
-- inline elements (tags, links, code spans, …). The blocks are built row by row from that:
-- a run of text rows between blank rows is a paragraph, list items or, when any row has
-- columns lined up with two or more spaces, a preformatted block that keeps its rows.

---@class site.Run an inline piece of a row
---@field k "text"|"tag"|"link"|"option"|"code"|"arg"|"key"|"url"
---@field s string the text: a tag's or link's name, a code span's inside, a URL, …
---@field line? integer the source line (tags and links)

---@class site.Tag
---@field name string
---@field line integer

---@class site.Block
---@field kind "heading"|"tags"|"para"|"term"|"li"|"pre"|"code"
---@field line integer the source line of its first row
---@field indent integer the column it starts at in the source
---@field level? integer heading: 2 or 3
---@field id? string heading: its anchor id (unique in its section)
---@field text? string heading: its plain text
---@field runs? site.Run[] heading
---@field tags? site.Tag[] tags: the anchors; heading: the tags on its row
---@field rows? site.Run[][] para, term, li, pre: one list of runs per source row
---@field marker? string li: "-", "•", "1.", …
---@field lang? string code: the language after `>`, if any
---@field lines? string[] code: its rows, the common indent removed

---@class site.Section
---@field number integer
---@field title string e.g. "Configuration"
---@field slug string the page's file name, e.g. "config.html"
---@field line integer the source line of its heading
---@field tags site.Tag[] every tag in it, its heading's first
---@field blocks site.Block[]

---@class site.Problem something the parser could not make sense of
---@field line integer
---@field col integer
---@field msg string

---@class site.Doc
---@field tagline string the first line's text after its tag
---@field errors site.Problem[] e.g. a code span not closed on its row, in line order
---@field index_tags site.Tag[] the tags before the first numbered section (the index page's)
---@field sections site.Section[]

---@class site.Vimdoc
local M = {}

-- Inline node types and how their text becomes a run.
---@type table<string, { k: string, strip: integer }>
local INLINE = {
  tag = { k = "tag", strip = 1 },
  taglink = { k = "link", strip = 1 },
  optionlink = { k = "option", strip = 0 },
  codespan = { k = "code", strip = 1 },
  argument = { k = "arg", strip = 0 },
  keycode = { k = "key", strip = 0 },
  url = { k = "url", strip = 0 },
}

---@class site.Special
---@field sc integer
---@field ec integer
---@field k string
---@field s string

---@class site.RowInfo what the tree says about one row
---@field skip? boolean a heading's `====`/`----` rule, the modeline
---@field heading? { level: integer, sc: integer, ec: integer, h1: boolean }
---@field li? { col: integer, ecol: integer, marker: string }
---@field code_start? { col: integer, lang?: string, rows: integer[] }
---@field code? boolean a row of a code block
---@field code_end? boolean the `<` row that ends a code block
---@field specials site.Special[]

---@param s string
---@return string
local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param s string
---@return integer
local function indent_of(s)
  return #s:match("^ *")
end

-- What an inline element the parser could not close is called in an error.
local UNCLOSED = {
  codespan = "code span",
  argument = "argument",
  taglink = "link",
  tag = "tag",
}

---Walk the tree and record, per row (0-based), what it is and its inline elements; and the
---inline elements the parser closed only by assuming the closing mark (a code span wrapped
---onto the next row: vimdoc ends it with the row) or found in a syntax error.
-- A parser without `prefix` (Neovim 0.11's) marks "- " items only, and not where the marker
-- ends: read the marker from the row as the newer parser does, "-", "•" or "1.".
local LI_PATTERNS = { "^(%s*)(%-)(%s+)%S", "^(%s*)(•)(%s+)%S", "^(%s*)(%d+%.)(%s+)%S" }

---A list item's marker at the start of a row, for a parser without `prefix`.
---@param line string
---@return { col: integer, ecol: integer, marker: string }|nil
local function li_of(line)
  for _, pattern in ipairs(LI_PATTERNS) do
    local lead, marker, gap = line:match(pattern)
    if lead then
      return { col = #lead, ecol = #lead + #marker + #gap, marker = marker }
    end
  end
  return nil
end

---@param root TSNode
---@param text string
---@param nrows integer
---@return table<integer, site.RowInfo>
---@param has_prefix boolean the parser marks a list item's marker (`prefix`)
---@return site.Problem[]
local function row_infos(root, text, nrows, has_prefix)
  ---@type table<integer, site.RowInfo>
  local infos = {}
  ---@type site.Problem[]
  local problems = {}
  local lines = vim.split(text, "\n", { plain = true })
  for r = 0, nrows - 1 do
    infos[r] = { specials = {} }
  end

  ---@param node TSNode
  ---@param type string
  ---@return TSNode|nil
  local function child_of(node, type)
    for child in node:iter_children() do
      if child:type() == type then
        return child
      end
    end
    return nil
  end

  ---The list marker of a `line_li` (from its `prefix`) or, for a parser without `prefix`, of a
  ---row that starts with one.
  ---@param node TSNode
  ---@param t string its type: "line_li" or "line"
  ---@param sr integer its first row
  local function list_item(node, t, sr)
    if has_prefix then
      local prefix = t == "line_li" and child_of(node, "prefix")
      if prefix then
        local pr, psc, _, pec = prefix:range()
        local marker = trim(vim.treesitter.get_node_text(prefix, text))
        infos[pr].li = { col = psc, ecol = pec, marker = marker }
      end
    elseif infos[sr] then
      infos[sr].li = infos[sr].li or li_of(lines[sr + 1])
    end
  end

  ---A backtick outside a code span: newer parsers (tree-sitter-vimdoc 4.2, Neovim 0.13) read an
  ---unclosed code span as a "`" and plain text, where older ones close it with a MISSING "`".
  ---@param node TSNode
  local function unclosed_backtick(node)
    local sr, sc = node:range()
    local rest = trim(lines[sr + 1]:sub(sc + 1))
    problems[#problems + 1] = { line = sr + 1, col = sc, msg = ("unclosed code span %s"):format(rest) }
  end

  ---An inline element: a special of its row, or a problem.
  ---@param node TSNode
  ---@param t string its type, a key of INLINE
  ---@param in_error boolean
  local function inline(node, t, in_error)
    local sr, sc, er, ec = node:range()
    local what = UNCLOSED[t] or t
    local s = vim.treesitter.get_node_text(node, text)
    if in_error then
      problems[#problems + 1] = { line = sr + 1, col = sc, msg = ("%s %s in a syntax error"):format(what, s) }
    elseif node:has_error() then
      problems[#problems + 1] = { line = sr + 1, col = sc, msg = ("unclosed %s %s"):format(what, s) }
    elseif sr == er and infos[sr] then
      local k = INLINE[t].k
      local strip = INLINE[t].strip
      s = s:sub(1 + strip, #s - strip)
      -- A key name with letters right after it is one word: CTRL-click, not CTRL-c + "lick".
      if k == "key" and s:find("%w$") then
        local more = lines[sr + 1]:match("^%w+", ec + 1)
        if more then
          s, ec = s .. more, ec + #more
        end
      end
      table.insert(infos[sr].specials, { sc = sc, ec = ec, k = k, s = s })
    end
  end

  ---@param node TSNode
  ---@param in_error boolean
  local function walk(node, in_error)
    local t = node:type()
    local sr, sc, er, ec = node:range()
    if INLINE[t] then
      inline(node, t, in_error)
      return
    end
    if t == "modeline" then
      for r = sr, ec == 0 and er - 1 or er do
        if infos[r] then
          infos[r].skip = true
        end
      end
      return
    end
    if t == "codeblock" then
      local lang = child_of(node, "language")
      local last = ec == 0 and er - 1 or er
      local rows = {}
      for r = sr + 1, last do
        if infos[r] then
          infos[r].code = true
          rows[#rows + 1] = r
        end
      end
      infos[sr].code_start = {
        col = sc,
        lang = lang and trim(vim.treesitter.get_node_text(lang, text)) or nil,
        rows = rows,
      }
      if ec == 0 and infos[er] then
        infos[er].code_end = true
      end
      return
    end
    if t == "h1" or t == "h2" or t == "h3" or t == "column_heading" then
      local heading = child_of(node, "heading")
      for child in node:iter_children() do
        if child:type() == "delimiter" and t ~= "column_heading" then
          local dr = child:range()
          infos[dr].skip = true
        end
      end
      if heading then
        local hr, hsc, _, hec = heading:range()
        local level = t == "column_heading" and (hsc > 0 and 3 or 2) or 2
        infos[hr].heading = { level = level, sc = hsc, ec = hec, h1 = t == "h1" }
      end
    elseif t == "line_li" or t == "line" then
      list_item(node, t, sr)
    end
    for child in node:iter_children() do
      if child:named() then
        walk(child, in_error or t == "ERROR")
      elseif child:type() == "`" and not (in_error or t == "ERROR") then
        unclosed_backtick(child)
      end
    end
  end

  walk(root, false)
  for r = 0, nrows - 1 do
    table.sort(infos[r].specials, function(a, b)
      return a.sc < b.sc
    end)
  end
  table.sort(problems, function(a, b)
    return a.line < b.line or a.line == b.line and a.col < b.col
  end)
  return infos, problems
end

---The runs of row `r` between byte columns `c0` and `c1` (0-based, end exclusive).
---@param line string
---@param specials site.Special[]
---@param r integer
---@param c0 integer
---@param c1 integer
---@return site.Run[]
local function runs_of(line, specials, r, c0, c1)
  local runs = {}
  local pos = c0
  local function text(to)
    if to > pos then
      runs[#runs + 1] = { k = "text", s = line:sub(pos + 1, to) }
    end
  end
  for _, sp in ipairs(specials) do
    if sp.sc >= pos and sp.ec <= c1 then
      text(sp.sc)
      runs[#runs + 1] = { k = sp.k, s = sp.s, line = r + 1 }
      pos = sp.ec
    end
  end
  text(c1)
  return runs
end

---The plain text of runs, as the reader sees it.
---@param runs site.Run[]
---@return string
function M.plain(runs)
  local out = {}
  for _, run in ipairs(runs) do
    out[#out + 1] = run.s
  end
  return trim(table.concat(out))
end

---A heading's anchor id: `_` and its words, lower case, joined by `-` (as neovim.io's help
---pages make them), unique among `used`.
---@param text string
---@param used table<string, boolean>
---@return string
local function heading_id(text, used)
  local base = "_" .. text:lower():gsub("[^%w_.]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  local id, n = base, 1
  while used[id] do
    n = n + 1
    id = base .. "-" .. n
  end
  used[id] = true
  return id
end

---@class site.Row a text row of a section, its text between two columns
---@field r integer the row (0-based)
---@field c0 integer
---@field c1 integer
---@field indent? integer the column its text starts at (set by flush)

---@class site.Builder the blocks of one section, built row by row
---@field lines string[]
---@field infos table<integer, site.RowInfo>
---@field blocks site.Block[]
---@field group site.Row[] text rows not yet made into blocks
---@field ids table<string, boolean>
---@field tags site.Tag[]

---Rows as one preformatted block: their line structure and spacing kept, less the common indent.
---@param b site.Builder
---@param group site.Row[]
local function preformatted(b, group)
  local min_indent = math.huge
  for _, g in ipairs(group) do
    min_indent = math.min(min_indent, g.indent)
  end
  local rows = {}
  for _, g in ipairs(group) do
    rows[#rows + 1] = runs_of(b.lines[g.r + 1], b.infos[g.r].specials, g.r, min_indent, g.c1)
  end
  b.blocks[#b.blocks + 1] = { kind = "pre", line = group[1].r + 1, indent = min_indent, rows = rows }
end

---Rows as paragraphs, terms and list items.
---@param b site.Builder
---@param group site.Row[]
local function prose(b, group)
  ---@type site.Block|nil
  local cur
  ---@type site.Block|nil
  local loose
  for _, g in ipairs(group) do
    local line = b.lines[g.r + 1]
    local specials = b.infos[g.r].specials
    local li = b.infos[g.r].li
    if li and li.col >= g.c0 then
      cur = {
        kind = "li",
        line = g.r + 1,
        indent = li.col,
        marker = li.marker,
        rows = { runs_of(line, specials, g.r, li.ecol, g.c1) },
      }
      b.blocks[#b.blocks + 1] = cur
    elseif
      cur
      and (
        cur.kind == "li" and g.indent > cur.indent
        or cur.kind == "para" and (g.indent == cur.indent or loose == cur and g.indent < cur.indent)
      )
    then
      if loose == cur then
        cur.indent, loose = g.indent, nil
      end
      table.insert(cur.rows, runs_of(line, specials, g.r, g.indent, g.c1))
    else
      -- A row or two followed by deeper rows is a term (`:Duet open [{agent}]`) they describe.
      if cur and cur.kind == "para" and g.indent > cur.indent and #cur.rows <= 2 then
        cur.kind = "term"
      end
      cur =
        { kind = "para", line = g.r + 1, indent = g.indent, rows = { runs_of(line, specials, g.r, g.indent, g.c1) } }
      b.blocks[#b.blocks + 1] = cur
      -- Text after the `<` that ends a code block: the rows below set the paragraph's indent.
      loose = g.c0 > 0 and cur or nil
    end
  end
end

---Make the pending text rows into blocks: preformatted from the first row with columns lined up
---(two or more spaces inside it), and prose before it when those rows are less indented (the
---sentence that introduces a table); else prose.
---@param b site.Builder
local function flush(b)
  local group = b.group
  b.group = {}
  local first ---@type integer|nil
  for i, g in ipairs(group) do
    local content = b.lines[g.r + 1]:sub(g.c0 + 1, g.c1)
    g.c1 = g.c0 + #content:gsub("%s+$", "")
    g.indent = g.c0 + indent_of(content)
    if not first and b.lines[g.r + 1]:sub(g.indent + 1, g.c1):find("%S  +%S") then
      first = i
    end
  end
  if #group == 0 then
    return
  elseif not first then
    prose(b, group)
    return
  end
  local split = first > 1
  for i = 1, first - 1 do
    split = split and group[i].indent < group[first].indent
  end
  if split then
    prose(b, vim.list_slice(group, 1, first - 1))
    preformatted(b, vim.list_slice(group, first))
  else
    preformatted(b, group)
  end
end

---The rows of a code block, without the common indent and the blank rows around them.
---@param lines string[]
---@param rows integer[]
---@return string[]
local function code_lines(lines, rows)
  local out = {}
  local min = math.huge
  for _, r in ipairs(rows) do
    local line = lines[r + 1]
    if line:find("%S") then
      min = math.min(min, indent_of(line))
    end
    out[#out + 1] = line
  end
  while #out > 0 and not out[#out]:find("%S") do
    out[#out] = nil
  end
  while #out > 0 and not out[1]:find("%S") do
    table.remove(out, 1)
  end
  for i, line in ipairs(out) do
    out[i] = line:find("%S") and line:sub(min + 1) or ""
  end
  return out
end

---Add row `r` of a section to its blocks.
---@param b site.Builder
---@param r integer
local function add_row(b, r)
  local info = b.infos[r]
  local line = b.lines[r + 1]
  for _, sp in ipairs(info.specials) do
    if sp.k == "tag" then
      b.tags[#b.tags + 1] = { name = sp.s, line = r + 1 }
    end
  end
  if info.skip or info.code then
    return
  end
  local h = info.heading
  if h then
    flush(b)
    local runs = runs_of(line, info.specials, r, h.sc, h.ec)
    local tags = {}
    for _, sp in ipairs(info.specials) do
      if sp.k == "tag" and (sp.sc >= h.ec or sp.ec <= h.sc) then
        tags[#tags + 1] = { name = sp.s, line = r + 1 }
      end
    end
    local text = M.plain(runs)
    b.blocks[#b.blocks + 1] = {
      kind = "heading",
      line = r + 1,
      indent = h.sc,
      level = h.level,
      text = text,
      id = heading_id(text, b.ids),
      runs = runs,
      tags = tags,
    }
    return
  end
  local c0, c1 = 0, #line
  if info.code_end then
    flush(b)
    c0 = 1
  end
  if info.code_start then
    c1 = info.code_start.col
  end
  -- Tags at the end of the row, after two spaces or alone on it, are anchors of what follows.
  local trailing = {}
  local first = #info.specials + 1
  for i = #info.specials, 1, -1 do
    local sp = info.specials[i]
    local after = line:sub(sp.ec + 1, i == #info.specials and c1 or info.specials[i + 1].sc)
    if sp.k ~= "tag" or after:find("%S") or sp.ec > c1 then
      break
    end
    first = i
  end
  if first <= #info.specials then
    local before = line:sub(c0 + 1, info.specials[first].sc)
    if not before:find("%S") or before:find("  $") then
      for i = first, #info.specials do
        trailing[#trailing + 1] = { name = info.specials[i].s, line = r + 1 }
      end
      c1 = math.max(c0, info.specials[first].sc)
    end
  end
  if #trailing > 0 then
    flush(b)
    b.blocks[#b.blocks + 1] = { kind = "tags", line = r + 1, indent = 0, tags = trailing }
  end
  if line:sub(c0 + 1, c1):find("%S") then
    b.group[#b.group + 1] = { r = r, c0 = c0, c1 = c1 }
  elseif not info.code_start and #trailing == 0 then
    flush(b)
  end
  if info.code_start then
    local li = info.li
    local indent = li and li.ecol or indent_of(line)
    flush(b)
    b.blocks[#b.blocks + 1] = {
      kind = "code",
      line = r + 1,
      indent = indent,
      lang = info.code_start.lang ~= "" and info.code_start.lang or nil,
      lines = code_lines(b.lines, info.code_start.rows),
    }
  end
end

---A section's file name: its first `duet-…` tag without the prefix, else its number.
---@param tags site.Tag[]
---@param number integer
---@param used table<string, boolean>
---@return string
local function slug_of(tags, number, used)
  local base = ("section-%d"):format(number)
  for _, tag in ipairs(tags) do
    local rest = tag.name:match("^duet%-(.+)$")
    if rest and rest:find("^[%w_-]+$") then
      base = rest:lower()
      break
    end
  end
  local slug, n = base, 1
  while used[slug] do
    n = n + 1
    slug = base .. "-" .. n
  end
  used[slug] = true
  return slug .. ".html"
end

---Parse a help file into the site's model.
---@class site.ParseOpts
---@field has_prefix? boolean the parser marks list markers (default: as M.has_prefix() says; tests set it)

---Whether this Neovim's vimdoc parser has the node `prefix` (a list item's marker; not in 0.11).
---@return boolean
function M.has_prefix()
  return (pcall(vim.treesitter.query.parse, "vimdoc", "(prefix)"))
end

---@param text string the help file
---@param opts? site.ParseOpts
---@return site.Doc
function M.parse(text, opts)
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  local source = table.concat(lines, "\n") .. "\n"
  local parser = vim.treesitter.get_string_parser(source, "vimdoc")
  local tree = parser:parse()[1]
  local has_prefix = opts and opts.has_prefix
  if has_prefix == nil then
    has_prefix = M.has_prefix()
  end
  local infos, problems = row_infos(tree:root(), source, #lines, has_prefix)

  ---@type site.Doc
  local doc = { tagline = "", index_tags = {}, sections = {}, errors = problems }
  -- The CONTENTS entries: a section's tag → its label ("Lua API").
  local labels = {} ---@type table<string, string>
  local slugs = {} ---@type table<string, boolean>
  ---@type site.Builder|nil
  local b
  for r = 0, #lines - 1 do
    local info = infos[r]
    local h = info.heading
    local number, title
    if h and h.h1 then
      number, title = trim(lines[r + 1]:sub(h.sc + 1, h.ec)):match("^(%d+)%.%s+(.-)$")
    end
    if number then
      local tags = {}
      for _, sp in ipairs(info.specials) do
        if sp.k == "tag" then
          tags[#tags + 1] = { name = sp.s, line = r + 1 }
        end
      end
      local label = tags[1] and labels[tags[1].name]
      ---@type site.Section
      local section = {
        number = tonumber(number) --[[@as integer]],
        title = label or (title:sub(1, 1):upper() .. title:sub(2):lower()),
        slug = slug_of(tags, tonumber(number) --[[@as integer]], slugs),
        line = r + 1,
        tags = tags,
        blocks = {},
      }
      if b then
        flush(b)
      end
      doc.sections[#doc.sections + 1] = section
      b = { lines = lines, infos = infos, blocks = section.blocks, group = {}, ids = {}, tags = section.tags }
    elseif b then
      add_row(b, r)
    else
      -- Before the first numbered section: the title line and CONTENTS, the index page's.
      for _, sp in ipairs(info.specials) do
        if sp.k == "tag" then
          doc.index_tags[#doc.index_tags + 1] = { name = sp.s, line = r + 1 }
        elseif sp.k == "link" then
          local label = lines[r + 1]:match("^%s*%d+%.%s+(.-)%s*%.%.")
          if label then
            labels[sp.s] = label
          end
        end
      end
      if r == 0 then
        local last = info.specials[1] and info.specials[1].sc == 0 and info.specials[1].ec or 0
        doc.tagline = trim(lines[1]:sub(last + 1))
      end
    end
  end
  if b then
    flush(b)
  end
  return doc
end

return M
