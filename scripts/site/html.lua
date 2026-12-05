-- The site's pages as HTML: the index (the manual's sections) and one page per section, each
-- with the header (title, search box), the sidebar (every section, the current one marked) and
-- previous/next links. Every link is relative, so the site works in any folder and from
-- file://. Pure: the model and the tag index in, strings out.

local here = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]*$") or "."
---@type site.Tags
local tags = dofile(here .. "/tags.lua")

---@class site.Html
local M = {}

M.REPO = "https://github.com/ksysoev/duet.nvim"

---@param s string
---@return string
function M.escape(s)
  return (s:gsub('[&<>"]', { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

local esc = M.escape

---@alias site.Resolver fun(name: string): string|nil the href of a tag from the page, or nil

---One inline run as HTML.
---@param run site.Run
---@param resolve site.Resolver
---@return string
local function run_html(run, resolve)
  local k, s = run.k, run.s
  if k == "text" then
    return esc(s)
  elseif k == "tag" then
    local id = tags.encode(s)
    return ('<a class="tag" id="%s" href="#%s">%s</a>'):format(esc(id), esc(id), esc(s))
  elseif k == "link" or k == "option" then
    local href = resolve(s)
    if not href then
      return ('<span class="broken">%s</span>'):format(esc(k == "link" and "|" .. s .. "|" or s))
    end
    local class = href:find("^https?:") and ' class="nvim"' or ""
    return ('<a%s href="%s">%s</a>'):format(class, esc(href), esc(s))
  elseif k == "code" then
    return ("<code>%s</code>"):format(esc(s))
  elseif k == "arg" then
    return ('<code class="arg">%s</code>'):format(esc(s))
  elseif k == "key" then
    return ("<kbd>%s</kbd>"):format(esc(s))
  elseif k == "url" and s:find("^https?://") then
    return ('<a href="%s">%s</a>'):format(esc(s), esc(s))
  end
  return esc(s)
end

---@param runs site.Run[]
---@param resolve site.Resolver
---@return string
local function runs_html(runs, resolve)
  local out = {}
  for _, run in ipairs(runs) do
    out[#out + 1] = run_html(run, resolve)
  end
  return table.concat(out)
end

---@param rows site.Run[][]
---@param sep string
---@param resolve site.Resolver
---@return string
local function rows_html(rows, sep, resolve)
  local out = {}
  for _, row in ipairs(rows) do
    out[#out + 1] = runs_html(row, resolve)
  end
  return table.concat(out, sep)
end

---The indent of a block, as the source has it: a CSS variable the stylesheet scales.
---@param indent integer
---@return string
local function indent_attr(indent)
  if indent <= 0 then
    return ""
  end
  return (' style="--in:%d"'):format(math.min(indent, 24))
end

---@param list site.Tag[]
---@param resolve site.Resolver
---@return string
local function tags_html(list, resolve)
  local out = {}
  for _, t in ipairs(list) do
    out[#out + 1] = run_html({ k = "tag", s = t.name }, resolve)
  end
  return table.concat(out, " ")
end

---@param marker string
---@return boolean
local function ordered(marker)
  return marker:find("^%d") ~= nil
end

---The blocks of a section as HTML. List items in a row, at one indent and of one kind
---(numbered or not), make one list.
---@param blocks site.Block[]
---@param resolve site.Resolver
---@return string
function M.blocks(blocks, resolve)
  local out = {}
  local carried = {} ---@type site.Tag[]
  local i = 1
  while i <= #blocks do
    local b = blocks[i]
    if b.kind == "li" then
      local tag = ordered(b.marker) and "ol" or "ul"
      local start = tag == "ol" and tonumber(b.marker:match("^%d+")) or 1
      local items = {}
      while blocks[i] and blocks[i].kind == "li" and blocks[i].indent == b.indent do
        if ordered(blocks[i].marker) ~= (tag == "ol") then
          break
        end
        items[#items + 1] = ("<li>%s</li>"):format(rows_html(blocks[i].rows, "\n", resolve))
        i = i + 1
      end
      local attrs = indent_attr(b.indent) .. (start ~= 1 and (' start="%d"'):format(start) or "")
      out[#out + 1] = ("<%s%s>\n%s\n</%s>"):format(tag, attrs, table.concat(items, "\n"), tag)
    else
      local attr = indent_attr(b.indent)
      if b.kind == "heading" then
        local el = b.level == 3 and "h3" or "h2"
        local tags_of = vim.list_extend(vim.list_extend({}, carried), b.tags)
        carried = {}
        -- So do the tags right below it, unless they are the next heading's.
        local below = blocks[i + 1]
        if below and below.kind == "tags" and not (blocks[i + 2] and blocks[i + 2].kind == "heading") then
          vim.list_extend(tags_of, below.tags)
          i = i + 1
        end
        -- The tags first: floated to the right of the text, or above it on a narrow screen,
        -- so a jump to one shows the heading's text below it.
        out[#out + 1] = ('<%s id="%s"%s>%s%s</%s>'):format(
          el,
          esc(b.id),
          attr,
          #tags_of > 0 and ('<span class="tags">%s</span>'):format(tags_html(tags_of, resolve)) or "",
          runs_html(b.runs, resolve),
          el
        )
      elseif b.kind == "tags" and blocks[i + 1] and blocks[i + 1].kind == "heading" then
        -- The tags above a heading go into it, so a link lands on the heading.
        carried = b.tags
      elseif b.kind == "tags" then
        out[#out + 1] = ('<div class="tags">%s</div>'):format(tags_html(b.tags, resolve))
      elseif b.kind == "para" then
        out[#out + 1] = ("<p%s>%s</p>"):format(attr, rows_html(b.rows, "\n", resolve))
      elseif b.kind == "term" then
        out[#out + 1] = ('<p class="term"%s>%s</p>'):format(attr, rows_html(b.rows, "<br>\n", resolve))
      elseif b.kind == "pre" then
        out[#out + 1] = ('<pre class="text"%s>%s</pre>'):format(attr, rows_html(b.rows, "\n", resolve))
      elseif b.kind == "code" then
        local class = b.lang and (' class="language-%s"'):format(esc(b.lang)) or ""
        out[#out + 1] = ('<pre class="code"%s><code%s>%s</code></pre>'):format(
          attr,
          class,
          esc(table.concat(b.lines, "\n"))
        )
      end
      i = i + 1
    end
  end
  return table.concat(out, "\n")
end

---@class site.PageOpts
---@field title string the document's title
---@field current? string the page's file name, marked in the sidebar
---@field sections site.Section[]
---@field main string the main content's HTML
---@field sidebar boolean

---A whole page: head, header with the search box (hidden until search.js shows it), the
---sidebar, the content and the footer.
---@param o site.PageOpts
---@return string
function M.page(o)
  local nav = ""
  if o.sidebar then
    local items = {}
    for _, s in ipairs(o.sections) do
      local current = s.slug == o.current and ' aria-current="page"' or ""
      items[#items + 1] = ('<li><a href="%s"%s>%d. %s</a></li>'):format(esc(s.slug), current, s.number, esc(s.title))
    end
    nav = ('<nav class="toc" aria-label="Sections">\n<ol>\n%s\n</ol>\n</nav>\n'):format(table.concat(items, "\n"))
  end
  return table.concat({
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    '<meta name="color-scheme" content="light dark">',
    ("<title>%s</title>"):format(esc(o.title)),
    '<link rel="stylesheet" href="style.css">',
    '<script src="search-index.js" defer></script>',
    '<script src="search.js" defer></script>',
    "</head>",
    "<body>",
    '<header class="top">',
    '<a class="brand" href="index.html">duet.nvim</a>',
    '<div class="search" role="search" hidden>',
    '<input id="search" type="search" role="combobox" placeholder="Search the manual" aria-label="Search the manual"'
      .. ' autocomplete="off" spellcheck="false" aria-controls="search-results" aria-expanded="false">',
    '<ul id="search-results" role="listbox" hidden></ul>',
    "</div>",
    "</header>",
    ('<div class="layout%s">'):format(o.sidebar and "" or " single"),
    nav .. "<main>",
    o.main,
    "</main>",
    "</div>",
    '<footer class="bottom">',
    ('Generated from <code>doc/duet.txt</code> · <a href="%s">duet.nvim on GitHub</a>'):format(M.REPO),
    "</footer>",
    "</body>",
    "</html>",
    "",
  }, "\n")
end

---The index page: title, tagline, the repo, the manual's sections.
---@param doc site.Doc
---@return string
function M.index(doc)
  local anchors = {}
  for _, t in ipairs(doc.index_tags) do
    local id = tags.encode(t.name)
    anchors[#anchors + 1] = ('<span id="%s"></span>'):format(esc(id))
  end
  local items = {}
  for _, s in ipairs(doc.sections) do
    items[#items + 1] = ('<li><a href="%s">%s</a></li>'):format(esc(s.slug), esc(s.title))
  end
  local main = table.concat({
    table.concat(anchors),
    "<h1>duet.nvim</h1>",
    ('<p class="tagline">%s</p>'):format(esc(doc.tagline)),
    ('<p>The user manual, from the plugin\'s help (<code>:help duet</code>). Source, issues and releases: <a href="%s">%s</a>.</p>'):format(
      M.REPO,
      esc(M.REPO:gsub("^https://", ""))
    ),
    "<h2>Contents</h2>",
    ('<ol class="contents">\n%s\n</ol>'):format(table.concat(items, "\n")),
  }, "\n")
  return M.page({ title = "duet.nvim manual", sections = doc.sections, main = main, sidebar = false })
end

---A section's page.
---@param doc site.Doc
---@param n integer the section's position in `doc.sections`
---@param resolve fun(name: string, page: string): string|nil
---@return string
function M.section(doc, n, resolve)
  local s = doc.sections[n]
  local function from_here(name)
    return resolve(name, s.slug)
  end
  local own = vim.tbl_filter(function(t)
    return t.line == s.line
  end, s.tags)
  local pager = {}
  local prev, next_ = doc.sections[n - 1], doc.sections[n + 1]
  pager[#pager + 1] = prev
      and ('<a rel="prev" href="%s"><span>Previous</span>%d. %s</a>'):format(
        esc(prev.slug),
        prev.number,
        esc(prev.title)
      )
    or '<a rel="prev" href="index.html"><span>Previous</span>Contents</a>'
  if next_ then
    pager[#pager + 1] = ('<a rel="next" href="%s"><span>Next</span>%d. %s</a>'):format(
      esc(next_.slug),
      next_.number,
      esc(next_.title)
    )
  end
  local main = table.concat({
    ('<h1><span class="num">%d.</span> %s <span class="tags">%s</span></h1>'):format(
      s.number,
      esc(s.title),
      tags_html(own, from_here)
    ),
    M.blocks(s.blocks, from_here),
    ('<nav class="pager" aria-label="Pages">%s</nav>'):format(table.concat(pager)),
  }, "\n")
  return M.page({
    title = ("%d. %s · duet.nvim"):format(s.number, s.title),
    current = s.slug,
    sections = doc.sections,
    main = main,
    sidebar = true,
  })
end

return M
