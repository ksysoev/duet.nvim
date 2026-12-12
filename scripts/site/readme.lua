-- The README as the landing page's content: parsed with Neovim's bundled `markdown` and
-- `markdown_inline` tree-sitter parsers into a model whose text is HTML. Pure: the text and a
-- link rewriter in, the model (or every error, by line) out.
--
-- What it reads: the title (`# …`), the tagline (a paragraph that is one bold run), the hero clip
-- (the first `<img>` before the first `##`), the caption (a paragraph that is one `<sub>`), the
-- other blocks before the first `##` (the intro), and each `##` and `###` section: its heading,
-- its blocks and, in a `<details>`, its clip. Blocks between `<!-- landing: skip -->` and
-- `<!-- landing: end -->` (or the end of the file) are left out: the README's own parts.
--
-- What it renders: headings, paragraphs, lists, fenced code blocks, inline code, emphasis (and
-- strikethrough), links
-- and the HTML the README uses (`<img>`, `<details>`/`<summary>`, `<sub>`). Everything else, an
-- unknown HTML tag included, is an error naming the line; all text is escaped.

---@class site.Clip
---@field src string
---@field alt string
---@field width integer the GIF's own size, so the page keeps its place while it loads
---@field height integer
---@field line integer

---@class site.ReadmeSection
---@field level integer 2 (`##`) or 3 (`###`)
---@field title string HTML
---@field id string from the heading's text: "Quick start" → "quick-start"
---@field line integer
---@field html string the blocks under the heading, before the next one
---@field list boolean its blocks are one list
---@field clip? site.Clip the `<img>` of its `<details>`

---@class site.Readme
---@field title string HTML
---@field tagline string HTML, without the bold
---@field intro string[] HTML blocks before the first `##` that are none of the others
---@field hero site.Clip
---@field caption? string HTML, without the `<sub>`
---@field sections site.ReadmeSection[]

---The model while the README is read: no title, tagline or hero yet.
---@class site.ReadmeDraft
---@field title? string
---@field tagline? string
---@field intro string[]
---@field hero? site.Clip
---@field caption? string
---@field sections site.ReadmeSection[]

---Where a link goes on the landing page, or nil and why it cannot.
---@alias site.LinkRewriter fun(url: string): string|nil, string|nil

---A tag, a comment or text of an HTML block, with the row (0-based) it starts on.
---@class site.HtmlToken
---@field kind "tag"|"comment"|"text"
---@field s string as written; a comment's text without `<!--` and `-->`, trimmed
---@field name? string a tag's name, lowercase
---@field attrs? string a tag's text after its name
---@field row integer

---@class site.ReadmeOpts
---@field source? string the README's name in errors (default "README.md")
---@field link? site.LinkRewriter default: the URL as it is

---@class site.ReadmeParser
local M = {}

---The comment that starts the parts the landing page leaves out, and the one that ends them.
M.SKIP = "landing: skip"
M.END = "landing: end"

---The entities an attribute's value may have, decoded.
local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', ["#39"] = "'" }

---Names of the blocks it cannot render, for errors.
local BLOCK_NAMES = {
  block_quote = "a block quote",
  thematic_break = "a thematic break",
  indented_code_block = "an indented code block",
  pipe_table = "a table",
  setext_heading = "a setext heading",
  link_reference_definition = "a link reference definition",
}

---@param s string
---@return string
local function esc(s)
  return (s:gsub('[&<>"]', { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

---@param node TSNode
---@return integer
local function start_byte(node)
  return select(3, node:start())
end

---@param node TSNode
---@return integer
local function end_byte(node)
  return select(3, node:end_())
end

---@param node TSNode
---@return integer
local function start_row(node)
  return (node:start())
end

---A heading's id: its text, lowercase, each run of other characters than letters and digits a `-`.
---@param text string
---@return string
local function slug(text)
  return (text:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
end

---@param text string
---@param opts? site.ReadmeOpts
---@return site.Readme|nil readme
---@return string[]|nil errors `<source>:<line>: …`, by line
function M.parse(text, opts)
  opts = opts or {}
  local source = opts.source or "README.md"
  local link = opts.link or function(url)
    return url
  end
  if text:sub(-1) ~= "\n" then
    text = text .. "\n"
  end

  local problems = {} ---@type { line: integer, msg: string, n: integer }[]
  ---@param row integer 0-based
  ---@param msg string
  local function fail(row, msg)
    problems[#problems + 1] = { line = row + 1, msg = msg, n = #problems + 1 }
  end

  local ok, parser = pcall(vim.treesitter.get_string_parser, text, "markdown")
  if not ok then
    return nil, { ("%s: no markdown parser: %s"):format(source, tostring(parser)) }
  end
  local root = parser:parse()[1]:root()

  ---@param node TSNode
  ---@return string
  local function node_text(node)
    return vim.treesitter.get_node_text(node, text)
  end

  ---An inline run's HTML: `src` is the text of an `inline` node that starts at row `row0`.
  ---@param src string
  ---@param row0 integer
  ---@return string
  local function inline(src, row0)
    local tree = vim.treesitter.get_string_parser(src, "markdown_inline"):parse()[1]

    ---@param node TSNode
    ---@return integer
    local function row(node)
      return row0 + start_row(node)
    end

    ---@param s string
    ---@return string
    local function plain(s)
      return esc((s:gsub("\n[ \t]+", "\n")))
    end

    local element ---@type fun(node: TSNode): string
    local subs = {} ---@type integer[] the rows of the <sub> tags still open

    ---The node's content: its children, and the text between them.
    ---@param node TSNode
    ---@param from? integer the byte the content starts at (default the node's start)
    ---@param to? integer the byte it ends at (default the node's end)
    ---@return string
    local function content(node, from, to)
      local out = {}
      local pos = from or start_byte(node)
      to = to or end_byte(node)
      for child in node:iter_children() do
        local s, e = start_byte(child), end_byte(child)
        if child:named() and s >= pos and e <= to then
          out[#out + 1] = plain(src:sub(pos + 1, s))
          out[#out + 1] = element(child)
          pos = e
        end
      end
      out[#out + 1] = plain(src:sub(pos + 1, to))
      return table.concat(out)
    end

    ---@param node TSNode
    ---@param kind string
    ---@return TSNode|nil
    local function child_of(node, kind)
      for c in node:iter_children() do
        if c:type() == kind then
          return c
        end
      end
      return nil
    end

    ---@param url string
    ---@param node TSNode
    ---@return string
    local function href(url, node)
      local to, err = link(url)
      if not to then
        fail(row(node), err or ("no target for the link " .. url))
        return "#"
      end
      return esc(to)
    end

    element = function(node)
      local kind = node:type()
      local s = src:sub(start_byte(node) + 1, end_byte(node))
      if kind == "emphasis_delimiter" or kind == "code_span_delimiter" then
        return ""
      elseif kind == "emphasis" then
        return "<em>" .. content(node) .. "</em>"
      elseif kind == "strong_emphasis" then
        return "<strong>" .. content(node) .. "</strong>"
      elseif kind == "strikethrough" then
        -- `~~a~~` is a strikethrough in a strikethrough: one <del>.
        local parent = node:parent()
        if parent and parent:type() == "strikethrough" then
          return content(node)
        end
        return "<del>" .. content(node) .. "</del>"
      elseif kind == "latex_block" then
        -- Text between two `$` (the parser's math): GitHub shows it as text, its markdown drawn.
        local d = s:match("^%$+")
        local lead, inner, trail = s:sub(#d + 1, -#d - 1):match("^(%s*)(.-)(%s*)$")
        return d .. lead .. inline(inner, row(node)) .. trail .. d
      elseif kind == "code_span" then
        local _, code = s:match("^(`+)(.-)%1$")
        code = (code or s):gsub("\n[ \t]*", " ")
        if code:match("^ .* $") and not code:match("^ +$") then
          code = code:sub(2, -2)
        end
        return "<code>" .. esc(code) .. "</code>"
      elseif kind == "inline_link" then
        if child_of(node, "link_title") then
          fail(row(node), "a link with a title, which the landing page cannot render")
        end
        local label = child_of(node, "link_text")
        local dest = child_of(node, "link_destination")
        local url = dest and src:sub(start_byte(dest) + 1, end_byte(dest)) or ""
        url = url:match("^<(.*)>$") or url
        return ('<a href="%s">%s</a>'):format(href(url, node), label and content(label) or "")
      elseif kind == "uri_autolink" then
        local url = s:sub(2, -2)
        return ('<a href="%s">%s</a>'):format(href(url, node), esc(url))
      elseif kind == "html_tag" then
        if s == "<sub>" then
          subs[#subs + 1] = row(node)
          return s
        elseif s == "</sub>" and #subs > 0 then
          subs[#subs] = nil
          return s
        elseif s == "</sub>" then
          fail(row(node), "a </sub> with no <sub>")
          return ""
        end
        fail(row(node), "an HTML tag the landing page cannot render: " .. s)
        return ""
      elseif kind == "backslash_escape" then
        return esc(s:sub(2))
      elseif kind == "entity_reference" or kind == "numeric_character_reference" then
        return s
      elseif kind == "hard_line_break" then
        return "<br>\n"
      elseif kind == "shortcut_link" then
        -- `[text]` with no definition: the text as written, as GitHub shows it.
        return plain(s)
      end
      fail(row(node), ("%s, which the landing page cannot render"):format((kind:gsub("_", " "))))
      return plain(s)
    end

    local html = content(tree:root())
    for _, r in ipairs(subs) do
      fail(r, "a <sub> with no </sub>")
    end
    return vim.trim(html)
  end

  ---The HTML of a block's inline content.
  ---@param block TSNode
  ---@return string
  local function inline_of(block)
    for c in block:iter_children() do
      if c:type() == "inline" then
        return inline(node_text(c), start_row(c))
      end
    end
    return ""
  end

  ---@param node TSNode
  local function unsupported(node)
    local kind = node:type()
    fail(
      start_row(node),
      ("%s, which the landing page cannot render"):format(BLOCK_NAMES[kind] or (kind:gsub("_", " ")))
    )
  end

  ---@param node TSNode
  ---@return string
  local function code_block(node)
    local lang, code = "", ""
    for c in node:iter_children() do
      if c:type() == "info_string" then
        lang = vim.trim(node_text(c)):match("^%S*")
      elseif c:type() == "code_fence_content" then
        code = node_text(c):gsub("\n$", "")
      end
    end
    -- In a list item, its lines without the indent of the fence.
    local indent = select(2, node:start())
    if indent > 0 then
      code = code:gsub("\n" .. (" ?"):rep(indent), "\n"):gsub("\n[ \t]*$", "")
    end
    local class = lang ~= "" and (' class="language-%s"'):format(esc(lang)) or ""
    return ('<pre class="code"><code%s>%s</code></pre>'):format(class, esc(code))
  end

  ---@param node TSNode
  ---@return string
  local function list(node)
    local ordered, first = false, nil
    local items = {}
    for item in node:iter_children() do
      if item:type() == "list_item" then
        local paragraphs, parts = 0, {} ---@type integer, string[]
        for c in item:iter_children() do
          local kind = c:type()
          if kind == "list_marker_dot" or kind == "list_marker_parenthesis" then
            ordered = true
            first = first or tonumber(node_text(c):match("%d+"))
          elseif kind == "paragraph" then
            paragraphs = paragraphs + 1
            parts[#parts + 1] = inline_of(c)
          elseif kind == "list" then
            parts[#parts + 1] = list(c)
          elseif kind == "fenced_code_block" then
            parts[#parts + 1] = code_block(c)
          elseif not (kind:find("^list_marker") or kind == "block_continuation") then
            -- Neither the marker of a bullet list nor the indent of a wrapped line.
            unsupported(c)
          end
        end
        if paragraphs > 1 then
          parts = vim.tbl_map(function(p)
            return (p:find("^<[ou]l") or p:find("^<pre")) and p or "<p>" .. p .. "</p>"
          end, parts)
        end
        items[#items + 1] = "<li>" .. table.concat(parts, "\n") .. "</li>"
      end
    end
    local open = ordered and (first and first ~= 1 and ('<ol start="%d">'):format(first) or "<ol>") or "<ul>"
    return ("%s\n%s\n</%s>"):format(open, table.concat(items, "\n"), ordered and "ol" or "ul")
  end

  ---The tags and text of an HTML block, with the row each starts on.
  ---@param node TSNode
  ---@return site.HtmlToken[]
  local function html_tokens(node)
    local s = node_text(node)
    local row0 = start_row(node)
    local out = {}
    local pos = 1
    ---@param at integer
    ---@return integer
    local function row_at(at)
      local _, n = s:sub(1, at - 1):gsub("\n", "")
      return row0 + n
    end
    while pos <= #s do
      local lt = s:find("<", pos, true)
      if lt ~= pos then
        local stop = (lt or #s + 1) - 1
        -- Its row is its first character's but blanks.
        local lead = #s:match("^%s*", pos)
        out[#out + 1] = { kind = "text", s = s:sub(pos, stop), row = row_at(math.min(pos + lead, stop)) }
        pos = stop + 1
      elseif s:sub(pos, pos + 3) == "<!--" then
        local _, close = s:find("-->", pos + 4, true)
        close = close or #s
        local body = s:sub(pos + 4, close - 3)
        out[#out + 1] = { kind = "comment", s = vim.trim(body), row = row_at(pos) }
        pos = close + 1
      else
        local tag, name, attrs = s:match("^(</?(%a%w*)([^>]*)>)", pos)
        if tag then
          out[#out + 1] = { kind = "tag", s = tag, name = name:lower(), attrs = attrs, row = row_at(pos) }
          pos = pos + #tag
        else
          out[#out + 1] = { kind = "text", s = "<", row = row_at(pos) }
          pos = pos + 1
        end
      end
    end
    return out
  end

  ---An `<img>` tag as a clip: src, alt, width and height, and no other attribute.
  ---@param attrs string
  ---@param row integer
  ---@return site.Clip|nil
  local function clip(attrs, row)
    local found = {} ---@type table<string, string>
    local rest = attrs:gsub('([%w-]+)="([^"]*)"', function(k, v)
      found[k:lower()] = v:gsub("&(#?%w+);", ENTITIES)
      return ""
    end)
    if not rest:match("^%s*/?%s*$") then
      fail(row, "an <img> attribute the landing page cannot read: " .. vim.trim(rest))
      return nil
    end
    for k in pairs(found) do
      if not vim.tbl_contains({ "src", "alt", "width", "height" }, k) then
        fail(row, ("an <img> with %s, which the landing page cannot render"):format(k))
        return nil
      end
    end
    local width, height = tonumber(found.width or ""), tonumber(found.height or "")
    if not (found.src and found.alt and width and height) then
      fail(row, "an <img> without src, alt, width and height")
      return nil
    end
    if not found.src:find("^https://") then
      fail(row, "an <img> whose src is not an https:// URL, which the site cannot show: " .. found.src)
      return nil
    end
    return { src = found.src, alt = found.alt, width = width, height = height, line = row + 1 }
  end

  -- Every block in order, headings included (the sections they open are not nested here).
  local blocks = {} ---@type TSNode[]
  ---@param node TSNode
  local function flatten(node)
    for c in node:iter_children() do
      if c:type() == "section" then
        flatten(c)
      else
        blocks[#blocks + 1] = c
      end
    end
  end
  flatten(root)

  local readme = { intro = {}, sections = {} } ---@type site.ReadmeDraft
  local title_row ---@type integer|nil
  local skipping = false
  local details ---@type integer|nil the row of the open <details>
  local in_summary = false
  local current ---@type (site.ReadmeSection|{ parts: string[], kinds: string[] })|nil
  local ids = {} ---@type table<string, integer>

  local html_token ---@type fun(t: site.HtmlToken)

  ---@param node TSNode
  local function html_block(node)
    for _, t in ipairs(html_tokens(node)) do
      if t.kind == "comment" then
        local marker = t.s:match("^landing:") and t.s:gsub("%s+", " ")
        if marker == M.SKIP then
          if skipping then
            fail(t.row, "<!-- " .. M.SKIP .. " --> inside another one")
          end
          skipping = true
        elseif marker == M.END then
          if not skipping then
            fail(t.row, "<!-- " .. M.END .. " --> with no <!-- " .. M.SKIP .. " --> before it")
          end
          skipping = false
        elseif marker then
          fail(t.row, ("an unknown landing page marker <!-- %s -->"):format(t.s))
        end
      elseif not skipping then
        html_token(t)
      end
    end
  end

  ---A tag or text of an HTML block, outside the README's own parts.
  ---@param t site.HtmlToken
  html_token = function(t)
    if t.kind == "text" then
      if not in_summary and t.s:find("%S") then
        fail(t.row, "text in an HTML block, which the landing page cannot render: " .. vim.trim(t.s))
      end
    elseif t.s:sub(2, 2) == "/" and (t.name == "details" or t.name == "summary") then
      if t.name == "details" then
        if not details then
          fail(t.row, "</details> with no <details>")
        end
        details = nil
      else
        in_summary = false
      end
    elseif t.name == "details" and t.attrs == "" then
      if details then
        fail(t.row, "a <details> inside another one")
      elseif not current then
        fail(t.row, "a <details> before the first section")
      end
      details = t.row
    elseif t.name == "summary" and t.attrs == "" then
      in_summary = true
    elseif t.name == "img" then
      local c = clip(t.attrs or "", t.row)
      if c and not current then
        if readme.hero then
          fail(t.row, "a second clip before the first section: the hero is the one at line " .. readme.hero.line)
        end
        readme.hero = readme.hero or c
      elseif c and current then
        if not details then
          fail(t.row, "a clip outside a <details>: the landing page shows a section's clip from its <details>")
        elseif current.clip then
          fail(t.row, "a second clip in a section: its clip is the one at line " .. current.clip.line)
        else
          current.clip = c
        end
      end
    else
      fail(t.row, "an HTML tag the landing page cannot render: " .. t.s)
    end
  end

  ---@param node TSNode
  local function heading(node)
    local level = 0
    for c in node:iter_children() do
      local n = c:type():match("^atx_h(%d)_marker$")
      level = n and tonumber(n) or level
    end
    local row = start_row(node)
    local title = inline_of(node)
    if level == 1 then
      if title_row or current then
        fail(row, "a second title (# heading)")
      else
        readme.title, title_row = title, row
      end
      return
    end
    if level > 3 then
      fail(row, ("a level %d heading, which the landing page cannot render: ## and ### only"):format(level))
      return
    end
    if details then
      fail(row, "a heading inside a <details>")
    end
    local plain = vim.trim(node_text(node):gsub("^#+", ""):gsub("#+%s*$", ""))
    local id = slug(plain)
    if ids[id] then
      fail(row, ("a second section with the id %q, also at line %d"):format(id, ids[id] + 1))
    end
    ids[id] = row
    current = { level = level, title = title, id = id, line = row + 1, parts = {}, kinds = {}, list = false, html = "" }
    readme.sections[#readme.sections + 1] = current --[[@as site.ReadmeSection]]
  end

  ---A block of HTML before the first section: the tagline, the caption, or the intro.
  ---@param node TSNode
  ---@param html string
  local function preamble(node, html)
    if node:type() == "paragraph" then
      local bold = html:match("^<strong>(.*)</strong>$")
      if bold and not bold:find("</strong>", 1, true) and not readme.tagline then
        readme.tagline = bold
        return
      end
      local sub = html:match("^<sub>(.*)</sub>$")
      if sub and not sub:find("</sub>", 1, true) and not readme.caption then
        readme.caption = sub
        return
      end
      html = "<p>" .. html .. "</p>"
    end
    readme.intro[#readme.intro + 1] = html
  end

  ---A block but an HTML one, outside the README's own parts.
  ---@param node TSNode
  local function block(node)
    local kind = node:type()
    if kind == "atx_heading" then
      heading(node)
    elseif kind == "paragraph" or kind == "list" or kind == "fenced_code_block" then
      if details then
        fail(
          start_row(node),
          ("a %s inside a <details>: a section's <details> holds its clip only"):format((kind:gsub("_", " ")))
        )
      end
      local html = kind == "paragraph" and inline_of(node) or kind == "list" and list(node) or code_block(node)
      if not current then
        preamble(node, html)
      else
        current.parts[#current.parts + 1] = kind == "paragraph" and "<p>" .. html .. "</p>" or html
        current.kinds[#current.kinds + 1] = kind
      end
    else
      unsupported(node)
    end
  end

  for _, node in ipairs(blocks) do
    if node:type() == "html_block" then
      html_block(node)
    elseif not skipping then
      block(node)
    end
  end
  if details then
    fail(details, "a <details> with no </details>")
  end
  for _, s in ipairs(readme.sections) do
    ---@cast s site.ReadmeSection|{ parts: string[], kinds: string[] }
    s.html = table.concat(s.parts, "\n")
    s.list = #s.kinds == 1 and s.kinds[1] == "list"
    s.parts, s.kinds = nil, nil
  end
  if not readme.title then
    fail(0, "no title: a # heading")
  end
  if not readme.tagline then
    fail(title_row or 0, "no tagline: a paragraph of bold text before the first section")
  end
  if not readme.hero then
    fail(title_row or 0, "no hero clip: an <img> before the first section")
  end

  if #problems > 0 then
    table.sort(problems, function(a, b)
      return a.line < b.line or a.line == b.line and a.n < b.n
    end)
    return nil, vim.tbl_map(function(p)
      return ("%s:%d: %s"):format(source, p.line, p.msg)
    end, problems)
  end
  return readme --[[@as site.Readme]]
end

return M
