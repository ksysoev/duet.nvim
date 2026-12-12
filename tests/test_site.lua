-- scripts/site.lua and scripts/site/: the documentation site built from doc/duet.txt. The pure
-- modules on small help texts (each vimdoc element's HTML, the section split, tag resolution,
-- the link check, the search index, the page shell), then the script on the real manual.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

---@type site.Vimdoc
local vimdoc = dofile("scripts/site/vimdoc.lua")
---@type site.Tags
local tags = dofile("scripts/site/tags.lua")
---@type site.Html
local html = dofile("scripts/site/html.lua")
---@type site.Search
local search = dofile("scripts/site/search.lua")
---@type site.Landing
local landing = dofile("scripts/site/landing.lua")

local T = MiniTest.new_set()

local RULE = string.rep("=", 78)

---A help line with `tag` right-aligned at column 78, after `text`.
---@param text string
---@param tag string e.g. "*duet-first*"
---@return string
local function right(text, tag)
  return text .. string.rep(" ", math.max(2, 78 - #text - #tag)) .. tag
end

---A help file: the title line, CONTENTS, then the sections, each `{ heading, tags, body }`.
---@param sections { [1]: string, [2]: string, [3]: string }[]
---@return string
local function help(sections)
  local lines = { "*t.txt*  A test manual", "", RULE, right("CONTENTS", "*t-contents*"), "" }
  for i, s in ipairs(sections) do
    lines[#lines + 1] = ("  %d. %s %s |%s|"):format(i, s[1]:sub(1, 1) .. s[1]:sub(2):lower(), "....", s[2])
  end
  for i, s in ipairs(sections) do
    vim.list_extend(lines, { "", RULE, right(("%d. %s"):format(i, s[1]:upper()), "*" .. s[2] .. "*"), "" })
    lines[#lines + 1] = s[3]
  end
  return table.concat(lines, "\n") .. "\n"
end

-- A section body with what the landing page takes from the manual: the install snippets after
-- *duet-installation* and *duet-rocks*, and the tags it links to.
local LANDING_BODY = table.concat({
  right("Start", "*duet-getting-started*"),
  right("Install", "*duet-installation*"),
  "With lazy.nvim: >lua",
  '    { "ksysoev/duet.nvim" }',
  "<",
  right("Rocks", "*duet-rocks*"),
  "With rocks.nvim: >vim",
  "    :Rocks install duet.nvim",
  "<",
  right("Links", "*duet-review* *duet-tools* *:Duet-walkthrough*"),
  right("More links", "*duet-send* *duet-plan* *:Duet-review-pr*"),
}, "\n")

-- Neovim's tags for the cases: tag → help file.
local NVIM = {
  ["'runtimepath'"] = "options.txt",
  ["packages"] = "repeat.txt",
  [":help"] = "helphelp.txt",
  ["help.txt"] = "help.txt",
  ["index"] = "index.txt",
}

---Parse a help file and index its tags, Neovim's from NVIM.
---@param text string
---@return site.Doc doc
---@return site.Index index
---@return string[] errors of the index and the link check
---@param opts? site.ParseOpts given to vimdoc.parse
local function build(text, opts)
  local doc = vimdoc.parse(text, opts)
  local index, index_errors = tags.build(doc, "t.txt")
  index.nvim = NVIM
  local errors = tags.problems(doc, "t.txt")
  vim.list_extend(errors, index_errors)
  vim.list_extend(errors, tags.check(doc, index, "t.txt"))
  return doc, index, tags.sort(errors, "t.txt")
end

---The HTML of the first section's blocks, for a body; a second section `duet-second` exists.
---@param body string
---@param opts? site.ParseOpts given to vimdoc.parse
---@return string
local function render(body, opts)
  local doc, index = build(help({ { "First", "duet-first", body }, { "Second", "duet-second", "Text." } }), opts)
  local page = doc.sections[1].slug
  return html.blocks(doc.sections[1].blocks, function(name)
    return tags.resolve(index, name, page)
  end)
end

T["vimdoc element"] = MiniTest.new_set({
  parametrize = {
    { "a paragraph, rows joined", "One line\nand the next.", { "<p>One line\nand the next.</p>" } },
    { "two paragraphs", "One.\n\nTwo.", { "<p>One.</p>\n<p>Two.</p>" } },
    { "HTML escaped", [[a < b & "c" > d]], { "<p>a &lt; b &amp; &quot;c&quot; &gt; d</p>" } },
    { "column heading", "Options ~\nText.", { '<h2 id="_options">Options</h2>', "<p>Text.</p>" } },
    { "indented column heading", "Top ~\n    sub ~\n        Text.", { '<h3 id="_sub" style="--in:4">sub</h3>' } },
    {
      "tags above a heading go into it",
      right("", "*duet-opt*") .. "\nopt ~\n    Text.",
      { '<h2 id="_opt"><span class="tags"><a class="tag" id="duet-opt" href="#duet-opt">duet-opt</a></span>opt</h2>' },
    },
    {
      "tag row before text",
      right("", "*duet-a*") .. "\nText.",
      { '<div class="tags"><a class="tag" id="duet-a" href="#duet-a">duet-a</a></div>', "<p>Text.</p>" },
    },
    {
      "trailing tag after a term",
      right(":Foo {x}", "*:Foo*") .. "\n    Does foo.",
      {
        '<div class="tags"><a class="tag" id="%3AFoo" href="#%3AFoo">:Foo</a></div>',
        '<p class="term">:Foo <code class="arg">{x}</code></p>',
        '<p style="--in:4">Does foo.</p>',
      },
    },
    {
      "inline tag",
      "See *duet-inline* here.",
      { '<p>See <a class="tag" id="duet-inline" href="#duet-inline">duet-inline</a> here.</p>' },
    },
    { "taglink on the page", "See |duet-first|.", { '<p>See <a href="#duet-first">duet-first</a>.</p>' } },
    {
      "taglink to another page",
      "See |duet-second|.",
      { '<p>See <a href="second.html#duet-second">duet-second</a>.</p>' },
    },
    {
      "taglink to Neovim's help",
      "See |packages| and |:help|.",
      {
        '<a class="nvim" href="https://neovim.io/doc/user/repeat/#packages">packages</a>',
        '<a class="nvim" href="https://neovim.io/doc/user/helphelp/#%3Ahelp">:help</a>',
      },
    },
    {
      "optionlink",
      "Set 'runtimepath' first.",
      { "<a class=\"nvim\" href=\"https://neovim.io/doc/user/options/#'runtimepath'\">'runtimepath'</a>" },
    },
    {
      "missing taglink",
      "See |nope|.",
      { '<p>See <span class="broken">|nope|</span>.</p>' },
    },
    { "codespan", "Run `:Duet review` now.", { "<p>Run <code>:Duet review</code> now.</p>" } },
    { "argument", "Give {base} here.", { '<p>Give <code class="arg">{base}</code> here.</p>' } },
    { "keycodes", "Press <CR> or CTRL-W.", { "<p>Press <kbd>&lt;CR&gt;</kbd> or <kbd>CTRL-W</kbd>.</p>" } },
    { "a key name and letters, one key", "A CTRL-click opens it.", { "<p>A <kbd>CTRL-click</kbd> opens it.</p>" } },
    {
      "url",
      "Docs: https://example.com/a?b=1&c=2 there.",
      { '<a href="https://example.com/a?b=1&amp;c=2">https://example.com/a?b=1&amp;c=2</a>' },
    },
    {
      "list",
      "- one\n- two, which\n  goes on",
      { "<ul>\n<li>one</li>\n<li>two, which\ngoes on</li>\n</ul>" },
    },
    { "numbered list", "1. one\n2. two", { "<ol>\n<li>one</li>\n<li>two</li>\n</ol>" } },
    {
      "code block, unchanged but for the common indent",
      'Example: >lua\n    if a < b and c then\n      print("&")\n    end\n<\nAfter.',
      {
        "<p>Example:</p>",
        '<pre class="code"><code class="language-lua">if a &lt; b and c then\n  print(&quot;&amp;&quot;)\nend</code></pre>',
        "<p>After.</p>",
      },
    },
    {
      "code block without a language",
      "Run: >\n    make\n<",
      { '<pre class="code"><code>make</code></pre>' },
    },
    {
      "text after the < that ends a code block, at the indent of the rows below",
      "- Do this: >lua\n    x()\n<  Then that, see\n  |duet-first|.",
      {
        "<li>Do this:</li>",
        '<pre class="code" style="--in:2"><code class="language-lua">x()</code></pre>',
        '<p style="--in:2">Then that, see\n<a href="#duet-first">duet-first</a>.</p>',
      },
    },
    {
      "a sentence, then a column block",
      "Keys:\n  q        close.\n  <CR>     open.",
      { "<p>Keys:</p>", '<pre class="text" style="--in:2">q        close.\n<kbd>&lt;CR&gt;</kbd>     open.</pre>' },
    },
    {
      "column block, preformatted with its links",
      "  q        close (|duet-first|).\n  <CR>     open.",
      {
        '<pre class="text" style="--in:2">q        close (<a href="#duet-first">duet-first</a>).\n<kbd>&lt;CR&gt;</kbd>     open.</pre>',
      },
    },
  },
})

T["vimdoc element"]["renders"] = function(_, body, expected)
  local out = render(body)
  for _, fragment in ipairs(expected) do
    if not out:find(fragment, 1, true) then
      error(("missing %q in:\n%s"):format(fragment, out))
    end
  end
end

-- Neovim 0.11's vimdoc parser has no `prefix` node: the marker is read from the text instead.
T["lists, with a parser without prefix"] = MiniTest.new_set({
  parametrize = {
    { "- one\n- two, which\n  goes on", "<ul>\n<li>one</li>\n<li>two, which\ngoes on</li>\n</ul>" },
    { "1. one\n2. two", "<ol>\n<li>one</li>\n<li>two</li>\n</ol>" },
    { "• one\n• two", "<ul>\n<li>one</li>\n<li>two</li>\n</ul>" },
    { "-1 is not an item.", "<p>-1 is not an item.</p>" },
  },
})

T["lists, with a parser without prefix"]["read the marker"] = function(body, expected)
  local out = render(body, { has_prefix = false })
  if not out:find(expected, 1, true) then
    error(("missing %q in:\n%s"):format(expected, out))
  end
end

T["vimdoc element"]["the modeline left out"] = function()
  local doc, index = build(help({ { "A", "duet-a", "Last words.\n\n vim:tw=78:ts=8:noet:ft=help:norl:" } }))
  local out = html.blocks(doc.sections[1].blocks, function(name)
    return tags.resolve(index, name, "a.html")
  end)
  eq(out, "<p>Last words.</p>")
end

T["sections"] = function()
  local doc = vimdoc.parse(help({
    { "Intro", "duet-intro", "Hello." },
    { "Lua api", "duet-api", "API." },
    { "Odd words", "odd-words", "x" },
  }))
  eq(doc.tagline, "A test manual")
  eq(
    vim.tbl_map(function(t)
      return t.name
    end, doc.index_tags),
    { "t.txt", "t-contents" }
  )
  eq(
    vim.tbl_map(function(s)
      return { s.number, s.title, s.slug, s.line, s.tags[1].name }
    end, doc.sections),
    {
      { 1, "Intro", "intro.html", 11, "duet-intro" },
      { 2, "Lua api", "api.html", 16, "duet-api" },
      { 3, "Odd words", "section-3.html", 21, "odd-words" },
    }
  )
  -- CONTENTS is not a section: no block holds its rows.
  eq(doc.sections[1].blocks[1].kind, "para")
end

T["sections: the CONTENTS label is the title"] = function()
  local text = help({ { "Lua api", "duet-api", "API." } }):gsub("1%. Lua api", "1. Lua API")
  eq(vimdoc.parse(text).sections[1].title, "Lua API")
end

T["encode"] = MiniTest.new_set({
  parametrize = {
    { "duet-config-agent", "duet-config-agent" },
    { ":Duet", "%3ADuet" },
    { "'runtimepath'", "'runtimepath'" },
    { "a b/c", "a%20b%2Fc" },
    { "duet.show()", "duet.show()" },
    { "é", "%C3%83%C2%A9" },
  },
})

T["encode"]["as neovim.io does"] = function(tag, id)
  eq(tags.encode(tag), id)
end

T["nvim_url"] = function()
  eq(tags.nvim_url("options.txt", "'rtp'"), "https://neovim.io/doc/user/options/#'rtp'")
  eq(tags.nvim_url("help.txt", "help.txt"), "https://neovim.io/doc/user/#help.txt")
  eq(tags.nvim_url("index.txt", "index"), "https://neovim.io/doc/user/vimindex/#index")
end

T["parse_nvim"] = function()
  eq(tags.parse_nvim("!\tchange.txt\t/*!*\n'rtp'\toptions.txt\t/*'rtp'*\n\n"), {
    ["!"] = "change.txt",
    ["'rtp'"] = "options.txt",
  })
end

T["resolve across pages"] = MiniTest.new_set({
  parametrize = {
    { "duet-a", "a.html", "#duet-a" },
    { "duet-a", "b.html", "a.html#duet-a" },
    { "duet-b", "a.html", "b.html#duet-b" },
    { "t-contents", "a.html", "index.html#t-contents" },
    { ":Duet-b", "a.html", "b.html#%3ADuet-b" },
    { "packages", "a.html", "https://neovim.io/doc/user/repeat/#packages" },
    { "nope", "a.html", vim.NIL },
  },
})

T["resolve across pages"]["gives the href"] = function(name, page, href)
  local doc = vimdoc.parse(help({
    { "A", "duet-a", "Text." },
    { "B", "duet-b", right(":Duet b", "*:Duet-b*") .. "\n    Text." },
  }))
  local index = tags.build(doc, "t.txt")
  index.nvim = NVIM
  eq(tags.resolve(index, name, page) or vim.NIL, href)
end

T["link check"] = MiniTest.new_set({
  parametrize = {
    { "every link has a target", "|duet-a| |packages| 'runtimepath'", {} },
    {
      "a link with no target, with its line",
      "|duet-a|\nthen |nope| and 'nooption'.",
      { "t.txt:12: no target for |nope|", "t.txt:12: no target for 'nooption'" },
    },
    {
      "a tag twice",
      "*duet-x* and\n*duet-x* again.",
      { "t.txt:12: duplicate tag *duet-x*, also at line 11" },
    },
    {
      "a code span wrapped onto the next line",
      "Run `:Duet\nreview` now.",
      { "t.txt:11: unclosed code span `:Duet" },
    },
    {
      "backticks around the arguments of a wrapped code span",
      "    Call `f(`{x}`, `{y}`,\n    `{z}` [, `{o}`])`, once.",
      -- The first error only: whether the next row gives one too depends on the parser
      -- (Neovim 0.11's gives none).
      { "t.txt:11: unclosed code span `," },
      true,
    },
    {
      "errors by line, whatever found them",
      "|nope|\n*duet-x* *duet-x*",
      { "t.txt:11: no target for |nope|", "t.txt:12: duplicate tag *duet-x*, also at line 12" },
    },
    {
      "a tag and a heading with one id",
      -- The tag before a space: tree-sitter-vimdoc 4.2 reads "*foo*." as no tag.
      "Options ~\nText *_options* here.",
      { 't.txt:11: duplicate anchor "_options" on a.html: heading "Options", also *_options* at line 12' },
    },
  },
})

T["link check"]["finds"] = function(_, body, expected, first)
  local _, _, errors = build(help({ { "A", "duet-a", body } }))
  eq(first and { errors[1] } or errors, expected)
end

T["search index"] = function()
  local doc = vimdoc.parse(help({
    { "A", "duet-a", "Opts ~\n" .. right("", "*duet-a-x*") .. "\n    Text." },
    { "B", "duet-b", right(":Duet b", "*:Duet-b*") .. "\n    Text." },
  }))
  local entries = search.entries(doc)
  eq(entries, {
    { t = "t.txt", k = "tag", h = "index.html#t.txt", s = "" },
    { t = "t-contents", k = "tag", h = "index.html#t-contents", s = "" },
    { t = "1. A", k = "section", h = "a.html", s = "1. A" },
    { t = "duet-a", k = "tag", h = "a.html#duet-a", s = "1. A" },
    { t = "Opts", k = "heading", h = "a.html#_opts", s = "1. A" },
    { t = "duet-a-x", k = "tag", h = "a.html#duet-a-x", s = "1. A" },
    { t = "2. B", k = "section", h = "b.html", s = "2. B" },
    { t = "duet-b", k = "tag", h = "b.html#duet-b", s = "2. B" },
    { t = ":Duet-b", k = "tag", h = "b.html#%3ADuet-b", s = "2. B" },
  })
  local script = search.script(entries)
  eq(script:sub(1, 28), "window.DUET_SEARCH_INDEX = [")
  eq(script:sub(-2), ";\n")
  eq(vim.json.decode(script:match("= (.*);\n$")), entries)
  eq(search.json({ entries[1] }), '[\n{"t":"t.txt","k":"tag","h":"index.html#t.txt","s":""}\n]')
end

-- The search box's ranking (search.js; search.find is the same in Lua).
local ENTRIES = {
  { t = "duet-review", k = "tag", h = "a", s = "" },
  { t = ":Duet-review", k = "tag", h = "b", s = "" },
  { t = "Sending a review", k = "heading", h = "c", s = "" },
  { t = "review", k = "heading", h = "d", s = "" },
  { t = "16. Review", k = "section", h = "e", s = "" },
  { t = "prereview", k = "tag", h = "f", s = "" },
  { t = "'runtimepath'", k = "tag", h = "g", s = "" },
  { t = "<Plug>(duet-send)", k = "tag", h = "h", s = "" },
}

T["search ranking"] = MiniTest.new_set({
  parametrize = {
    { "the case typed first", "Duet rev", { "b", "a" } },
    { "else the manual's order", "duet rev", { "a", "b" } },
    { "leading punctuation ignored, - as a space", ":duet review", { "a", "b" } },
    { "a quote ignored", "'runtime", { "g" } },
    { "a < ignored", "<plug>", { "h" } },
    {
      "a prefix, a word's start, elsewhere; then the case typed, the kind",
      "review",
      { "d", "a", "b", "c", "e", "f" },
    },
    { "no match", "nothing", {} },
    { "an empty query", " - ", {} },
  },
})

T["search ranking"]["finds"] = function(_, query, hrefs)
  eq(
    vim.tbl_map(function(e)
      return e.h
    end, search.find(ENTRIES, query)),
    hrefs
  )
end

---@param page string
---@param pattern string
---@return string[]
local function all(page, pattern)
  local found = {}
  for m in page:gmatch(pattern) do
    found[#found + 1] = m
  end
  return found
end

T["page shell"] = function()
  local doc, index = build(help({ { "A", "duet-a", "a" }, { "B", "duet-b", "b" }, { "C", "duet-c", "c" } }))
  local function resolve(name, page)
    return tags.resolve(index, name, page)
  end
  local first, middle, last =
    html.section(doc, 1, resolve), html.section(doc, 2, resolve), html.section(doc, 3, resolve)
  -- The sidebar lists every section and marks the current one.
  eq(all(middle, '<li><a href="([%w.]+)"'), { "a.html", "b.html", "c.html" })
  eq(all(middle, 'href="([%w.]+)" aria%-current="page"'), { "b.html" })
  -- Previous and next; the first goes back to the index, the last has no next.
  eq(all(first, '<a rel="(%w+)" href="([%w.]+)"'), { "prev", "next" })
  eq(all(first, '<a rel="%w+" href="([%w.]+)"'), { "index.html", "b.html" })
  eq(all(middle, '<a rel="%w+" href="([%w.]+)"'), { "a.html", "c.html" })
  eq(all(last, '<a rel="%w+" href="([%w.]+)"'), { "b.html" })
  -- The heading, its tag an anchor; the search box hidden until search.js shows it.
  MiniTest.expect.equality(middle:find('<h1><span class="num">2.</span> B <span class="tags">', 1, true) ~= nil, true)
  MiniTest.expect.equality(middle:find('id="duet-b" href="#duet-b"', 1, true) ~= nil, true)
  MiniTest.expect.equality(middle:find('<div class="search" role="search" hidden>', 1, true) ~= nil, true)
  -- Every link is relative.
  for _, page in ipairs({ first, middle, last }) do
    eq(all(page, '(href="/)'), {})
    eq(all(page, '(src="/)'), {})
  end
end

---@param body string the first section's body
---@return string|nil page
---@return string|nil err
local function landing_page(body)
  local doc, index = build(help({ { "A", "duet-a", body }, { "B", "duet-b", "b" } }))
  return html.index(doc, function(name, page)
    return tags.resolve(index, name, page)
  end)
end

T["landing page"] = function()
  local page = assert(landing_page(LANDING_BODY))
  -- The tagline, the two clips, each with its alt text and size; all but the hero lazy-loaded; the
  -- caption, and the editor's tools among the other features.
  eq(page:find(html.escape(landing.TAGLINE), 1, true) ~= nil, true)
  local imgs = all(page, "<img [^>]*>")
  eq(#imgs, 4)
  for i, key in ipairs({ "walkthrough", "review", "plan", "review-pr" }) do
    local gif = landing.GIFS[key]
    eq(imgs[i], landing.img(gif, i == 1))
    for _, attr in ipairs({ 'src="https://', ' alt="[^"]+"', ' width="%d+"' }) do
      eq({ key, attr, imgs[i]:find(attr) ~= nil }, { key, attr, true })
    end
    eq(imgs[i]:find(' height="%d+"') ~= nil, true)
    eq(imgs[i]:find(i == 1 and ' fetchpriority="high"' or ' loading="lazy"', 1, true) ~= nil, true)
  end
  eq(page:find('<p class="demo-caption">' .. html.escape(landing.DEMO_CAPTION) .. "</p>", 1, true) ~= nil, true)
  local more = assert(page:match('<section class="more%-features">(.-)</section>'))
  for _, tool in ipairs({ "open_file", "show", "get_context" }) do
    eq({ tool, more:find("<code>" .. tool .. "</code>", 1, true) ~= nil }, { tool, true })
  end
  -- The install snippets, as the manual has them.
  eq(
    page:find('<code class="language-lua">' .. html.escape('{ "ksysoev/duet.nvim" }') .. "</code>", 1, true) ~= nil,
    true
  )
  eq(page:find('<code class="language-vim">:Rocks install duet.nvim</code>', 1, true) ~= nil, true)
  -- Links: Getting started, the manual's first section, the Setup tag, each section, the repo; all
  -- relative but the web's.
  eq(all(page, 'class="button primary" href="([^"]+)"'), { "a.html#duet-getting-started" })
  eq(page:find('<a class="button" href="a.html">Read the manual</a>', 1, true) ~= nil, true)
  eq(page:find('href="a.html#duet-installation">Setup</a>', 1, true) ~= nil, true)
  eq(all(page, '<li><a href="([%w.]+)">'), { "a.html", "b.html" })
  eq(page:find('href="' .. landing.ROADMAP .. '"', 1, true) ~= nil, true)
  eq(page:find("early development", 1, true) ~= nil, true)
  eq(all(page, '(href="/)'), {})
  eq(all(page, '(src="/)'), {})
  -- The anchors of the tags before the first section stay on the index.
  eq(all(page, '<span id="([%w.-]+)"></span>'), { "t.txt", "t-contents" })
end

T["landing page: fails without"] = MiniTest.new_set({
  parametrize = {
    { "the lazy.nvim snippet", LANDING_BODY:gsub(">lua\n[^<]*<\n", "Text.\n", 1), "after *duet-installation*" },
    { "the rocks.nvim snippet", LANDING_BODY:gsub(">vim\n[^<]*<\n", "Text.\n", 1), "after *duet-rocks*" },
    { "a tag it links to", LANDING_BODY:gsub("%*duet%-plan%*", "", 1), "does not have: *duet-plan*" },
  },
})

T["landing page: fails without"]["it"] = function(_, body, err)
  local page, got = landing_page(body)
  eq(page, nil)
  eq({ got, (got or ""):find(err, 1, true) ~= nil }, { got, true })
end

-- The clips the landing page and the README show that CI does not render yet, as they have no
-- fixture: they keep their user-attachments URL until they do.
local WAITING_FOR_FIXTURE = {}

T["landing page: the README has its tagline, clips and caption"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  eq(readme:find("**" .. landing.TAGLINE .. "**", 1, true) ~= nil, true)
  eq(readme:find(landing.DEMO_CAPTION, 1, true) ~= nil, true)
  for key, gif in pairs(landing.GIFS) do
    eq({ key, readme:find('alt="' .. gif.alt .. '" src="' .. gif.url .. '"', 1, true) ~= nil }, { key, true })
  end
  -- Every image the README shows is a landing page clip.
  local urls = {}
  for _, gif in pairs(landing.GIFS) do
    urls[gif.url] = true
  end
  for _, src in ipairs(all(readme, '<img [^>]*src="([^"]+)"')) do
    eq({ src, urls[src] == true }, { src, true })
  end
  -- Four clips: the hero, then the other three each collapsed under its feature's section.
  eq(#all(readme, "<img "), 4)
  local folded = {}
  for block in readme:gmatch("<details><summary>Watch the demo</summary>(.-)</details>") do
    for _, src in ipairs(all(block, '<img [^>]*src="([^"]+)"')) do
      folded[#folded + 1] = src
    end
  end
  table.sort(folded)
  eq(folded, { landing.GIFS.plan.url, landing.GIFS["review-pr"].url, landing.GIFS.review.url })
end

T["the README: its sections"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local headings = all(readme, "\n(##+ [^\n]+)")
  eq(headings, {
    "## Features",
    "### Walkthrough",
    "### Review loop",
    "### Plan review",
    "### PR review",
    "### And more",
    "## Requirements",
    "## Install",
    "## Quick start",
    "## Documentation",
  })
  -- The quick start: four steps, then the Getting started page.
  local quick = assert(readme:match("\n## Quick start\n(.-)\n## "))
  eq(#all("\n" .. quick, "\n%d%. "), 4)
  eq(quick:find("https://ksysoev.github.io/duet.nvim/getting-started.html", 1, true) ~= nil, true)
  -- The contributing guide holds the demo's replay and record, and the README points to it.
  eq(readme:find("[CONTRIBUTING.md](CONTRIBUTING.md)", 1, true) ~= nil, true)
  eq(readme:find("[AGENTS.md](AGENTS.md)", 1, true) ~= nil, true)
  local contributing = table.concat(vim.fn.readfile("CONTRIBUTING.md"), "\n")
  eq(contributing:find("`mise run demo`", 1, true) ~= nil, true)
  eq(contributing:find("`mise run demo:record review`", 1, true) ~= nil, true)
end

T["the README: its lazy.nvim spec maps the three keys"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local install = assert(readme:match("\n## Install\n(.-)\n## "))
  local code = assert(install:match("```lua\n(.-)```"))
  local spec = assert(loadstring("return " .. code))()
  eq(spec[1], "ksysoev/duet.nvim")
  eq(spec.cmd, "Duet")
  eq(spec.opts, {})
  local keys = vim.tbl_map(function(k)
    return { k[1], k[2], k.mode or "n" }
  end, spec.keys)
  eq(keys, {
    { "<leader>aa", "<Plug>(duet-toggle)", "n" },
    { "<leader>ap", "<Plug>(duet-send)", "n" },
    { "<leader>ap", "<Plug>(duet-send-selection)", "x" },
    { "<leader>ar", "<Plug>(duet-review)", "n" },
  })
end

T["the README: every :help tag it names is in the manual"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local manual = table.concat(vim.fn.readfile("doc/duet.txt"), "\n")
  local named = all(readme, "`:help ([^`]+)`")
  eq(#named > 0, true)
  for _, tag in ipairs(named) do
    eq({ tag, manual:find("*" .. tag .. "*", 1, true) ~= nil }, { tag, true })
  end
end

T["landing page: each clip is one CI renders"] = function()
  for key, gif in pairs(landing.GIFS) do
    local fixture = vim.uv.fs_stat("demo/fixtures/" .. key .. "/fixture.json") ~= nil
    if WAITING_FOR_FIXTURE[key] then
      -- Not on Pages yet: CI renders it once it has a fixture, and then it leaves this list.
      eq({ key, gif.url:find("^https://github%.com/user%-attachments/assets/") ~= nil }, { key, true })
      eq({ key, fixture }, { key, false })
    else
      -- Served from Pages, where the Site workflow puts the GIF it renders from the clip's tape and
      -- fixture (demo/render.sh: every clip that has one).
      eq({ key, gif.url }, { key, landing.DEMO_URL .. key .. ".gif" })
      eq({ key, fixture }, { key, true })
      local tape = table.concat(vim.fn.readfile("demo/" .. key .. ".tape"), "\n")
      eq({ key, tape:find("\nOutput demo/out/" .. key .. ".gif\n", 1, true) ~= nil }, { key, true })
    end
  end
end

---Run scripts/site.lua into `out` (default a new directory), on `help_file` when given.
---@param help_file? string
---@param out? string
---@return vim.SystemCompleted result
---@return string out the output directory
local function run_script(help_file, out)
  out = out or h.tmp_dir() .. "/site"
  local cmd = { vim.v.progpath, "--clean", "-l", "scripts/site.lua", out }
  if help_file then
    cmd[#cmd + 1] = help_file
  end
  return vim.system(cmd, { text = true }):wait(h.timeout(60000)), out
end

T["the script builds the real manual"] = function()
  local result, out = run_script()
  eq({ result.code, result.stderr }, { 0, "" })
  local lines = vim.fn.readfile("doc/duet.txt")
  local numbered = 0
  for i, line in ipairs(lines) do
    if line:match("^=+$") and lines[i + 1] and lines[i + 1]:match("^%d+%. ") then
      numbered = numbered + 1
    end
  end
  local pages = vim.fn.glob(out .. "/*.html", false, true)
  eq(#pages, numbered + 1)
  eq(numbered, 19)
  for _, file in ipairs({ "index.html", "style.css", "search.js", "search-index.js" }) do
    eq({ file, vim.fn.filereadable(out .. "/" .. file) }, { file, 1 })
  end

  -- The lazy.nvim spec of Setup, as the manual has it (less the help file's 4-column indent).
  local setup = table.concat(vim.fn.readfile(out .. "/setup.html"), "\n")
  local spec = {}
  local start = vim.fn.index(lines, "mappings (|duet-plug|): >lua") + 2
  for i = start, #lines do
    if lines[i] == "<" then
      break
    end
    spec[#spec + 1] = lines[i]:sub(5)
  end
  eq(spec[2], '  "ksysoev/duet.nvim",')
  local escaped = html.escape(table.concat(spec, "\n"))
  eq(setup:find('<code class="language-lua">' .. escaped .. "</code>", 1, true) ~= nil, true)

  -- The landing page: its install snippets are Setup's, every local link has its page and anchor.
  local index_html = table.concat(vim.fn.readfile(out .. "/index.html"), "\n")
  local rocks_at = vim.fn.index(lines, "release tag `vX.Y.Z` is the rock version `X.Y.Z`): >vim")
  eq(rocks_at >= 0, true)
  local rocks = lines[rocks_at + 2]:sub(5)
  eq(rocks, ":Rocks install duet.nvim")
  eq(index_html:find('<code class="language-lua">' .. escaped .. "</code>", 1, true) ~= nil, true)
  eq(index_html:find('<code class="language-vim">' .. html.escape(rocks) .. "</code>", 1, true) ~= nil, true)
  local hrefs_of_index = all(index_html, 'href="([^"]+)"')
  eq(vim.tbl_contains(hrefs_of_index, "setup.html#duet-installation"), true)
  -- Getting started is a page of its own, the landing page's first button.
  eq(all(index_html, 'class="button primary" href="([^"]+)"'), { "getting-started.html#duet-getting-started" })
  eq(vim.fn.filereadable(out .. "/getting-started.html"), 1)
  -- Each link of the README to the web manual has its page and anchor in the build (the clips
  -- are not part of it: the test of the clips checks those).
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local site_links = all(readme, 'https://ksysoev%.github%.io/duet%.nvim/([^%s%)%]"]*)')
  eq(#site_links > 5, true)
  for _, href in ipairs(site_links) do
    if not href:find("^demo/") then
      local file, id = href:match("^([^#]*)#?(.*)$")
      file = file ~= "" and file or "index.html"
      local text = table.concat(vim.fn.readfile(out .. "/" .. file), "\n")
      eq({ href, id == "" or text:find('id="' .. id .. '"', 1, true) ~= nil }, { href, true })
    end
  end
  for _, href in ipairs(hrefs_of_index) do
    if not href:find("^https://") then
      local file, id = href:match("^([^#]*)#?(.*)$")
      file = file ~= "" and file or "index.html"
      local text = table.concat(vim.fn.readfile(out .. "/" .. file), "\n")
      eq({ href, id == "" or text:find('id="' .. id .. '"', 1, true) ~= nil }, { href, true })
    end
  end

  -- A link to another section's tag, and to Neovim's help.
  eq(setup:find('href="config.html#duet-config-agent"', 1, true) ~= nil, true)
  eq(setup:find("href=\"https://neovim.io/doc/user/options/#'runtimepath'\"", 1, true) ~= nil, true)
  local config = table.concat(vim.fn.readfile(out .. "/config.html"), "\n")
  eq(config:find('id="duet-config-agent"', 1, true) ~= nil, true)

  -- The search index has the command and the option's tag.
  local index_js = table.concat(vim.fn.readfile(out .. "/search-index.js"), "\n")
  local entries = vim.json.decode(index_js:match("= (.*);$"))
  local hrefs = {}
  for _, e in ipairs(entries) do
    hrefs[e.t] = e.h
  end
  eq(hrefs[":Duet-review"], "commands.html#%3ADuet-review")
  eq(hrefs["duet-config-agent"], "config.html#duet-config-agent")
  -- Typing part of them puts them first, where Enter goes.
  eq(search.find(entries, "Duet rev")[1].t, ":Duet-review")
  eq(search.find(entries, ":Duet review")[1].t, ":Duet-review")
  eq(search.find(entries, "config-ag")[1].t, "duet-config-agent")
end

T["the script removes the pages an earlier build had, and nothing else"] = function()
  local dir = h.tmp_dir()
  h.write_file(dir, "t.txt", help({ { "A", "duet-a", LANDING_BODY } }))
  local out = dir .. "/site"
  h.write_file(out, "old.html", "<p>a section since renamed</p>")
  h.write_file(out, "a.html", "<p>stale</p>")
  h.write_file(out, "notes.txt", "kept")
  local result = run_script(dir .. "/t.txt", out)
  eq({ result.code, result.stderr }, { 0, "" })
  eq(vim.fn.filereadable(out .. "/old.html"), 0)
  eq(vim.fn.readfile(out .. "/notes.txt"), { "kept" })
  eq(table.concat(vim.fn.readfile(out .. "/a.html"), "\n"):find("stale", 1, true), nil)
  eq(vim.fn.filereadable(out .. "/index.html"), 1)
end

T["the script fails on a link with no target, writing nothing"] = function()
  local dir = h.tmp_dir()
  local file = dir .. "/bad.txt"
  h.write_file(dir, "bad.txt", help({ { "A", "duet-a", "See |nope|.\n*duet-a* again." } }))
  local result, out = run_script(file)
  eq(result.code, 1)
  eq(vim.split(vim.trim(result.stderr), "\n"), {
    file .. ":11: no target for |nope|",
    file .. ":12: duplicate tag *duet-a*, also at line 9",
    "site: 2 error(s), nothing written",
  })
  eq(vim.fn.isdirectory(out), 0)
end

return T
