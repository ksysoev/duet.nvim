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
---@type site.ReadmeParser
local readme_parser = dofile("scripts/site/readme.lua")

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

-- A section body with the tags the landing page and its README link to.
local LANDING_BODY = table.concat({
  right("Start", "*duet-getting-started*"),
  right("Links", "*duet-review* *duet-tools* *:Duet-x*"),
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

-- The README's start for the cases: title, tagline, hero, caption and intro (lines 1 to 9), then a
-- section `## S` at line 11 whose body starts at line 13.
local README_HEAD = table.concat({
  "# duet.nvim",
  "",
  "**The *tagline*.**",
  "",
  '<img width="1280" height="720" alt="The hero" src="https://ksysoev.github.io/duet.nvim/demo/explain.gif" />',
  "",
  "<sub>The caption.</sub>",
  "",
  "The intro.",
}, "\n")

---Parse a README of README_HEAD and a section `## S` with `body`.
---@param body string
---@param opts? site.ReadmeOpts
---@return site.Readme|nil
---@return string[]|nil errors
local function readme_of(body, opts)
  return readme_parser.parse(README_HEAD .. "\n\n## S\n\n" .. body .. "\n", opts)
end

T["README element"] = MiniTest.new_set({
  parametrize = {
    { "a paragraph, rows joined", "One line\nand the next.", "<p>One line\nand the next.</p>" },
    { "two paragraphs", "One.\n\nTwo.", "<p>One.</p>\n<p>Two.</p>" },
    { "HTML escaped", [[a < b & "c" > d]], "<p>a &lt; b &amp; &quot;c&quot; &gt; d</p>" },
    { "emphasis", "*a* _b_ **c** __d__", "<p><em>a</em> <em>b</em> <strong>c</strong> <strong>d</strong></p>" },
    { "nested emphasis", "**a *b* c**", "<p><strong>a <em>b</em> c</strong></p>" },
    { "inline code, escaped", "`a <b> & c`", "<p><code>a &lt;b&gt; &amp; c</code></p>" },
    { "inline code with a backtick", "`` a`b ``", "<p><code>a`b</code></p>" },
    { "inline code wrapped", "`a\nb`", "<p><code>a b</code></p>" },
    { "a link", "[a `b`](https://x.org/a?b=1&c)", '<p><a href="https://x.org/a?b=1&amp;c">a <code>b</code></a></p>' },
    { "an autolink", "<https://x.org/>", '<p><a href="https://x.org/">https://x.org/</a></p>' },
    { "a backslash escape", [[\*a\* \<b\>]], "<p>*a* &lt;b&gt;</p>" },
    { "an entity", "a &amp; b &#8212; c", "<p>a &amp; b &#8212; c</p>" },
    { "brackets with no link", "a [b] c", "<p>a [b] c</p>" },
    { "a hard line break", "a\\\nb", "<p>a<br>\nb</p>" },
    { "<sub>", "<sub>a</sub>", "<p><sub>a</sub></p>" },
    { "a strikethrough", "a ~~b~~ c", "<p>a <del>b</del> c</p>" },
    { "two dollar signs, as written", "$5 and $6", "<p>$5 and $6</p>" },
    {
      "markdown between two dollar signs",
      "$5 and [a `b`](https://x.org/) $6",
      '<p>$5 and <a href="https://x.org/">a <code>b</code></a> $6</p>',
    },
    { "a link in angle brackets", "[a](<https://x.org/b c>)", '<p><a href="https://x.org/b c">a</a></p>' },
    {
      "a fenced code block in a list item",
      "1. a\n\n   ```lua\n   local x\n     y()\n   ```\n2. b",
      '<ol>\n<li>a\n<pre class="code"><code class="language-lua">local x\n  y()</code></pre></li>\n<li>b</li>\n</ol>',
    },
    { "a bullet list", "- a\n- b", "<ul>\n<li>a</li>\n<li>b</li>\n</ul>" },
    { "a list item wrapped", "- a\n  b\n- c", "<ul>\n<li>a\nb</li>\n<li>c</li>\n</ul>" },
    { "an ordered list", "1. a\n2. b", "<ol>\n<li>a</li>\n<li>b</li>\n</ol>" },
    { "an ordered list from 3", "3. a\n4. b", '<ol start="3">\n<li>a</li>\n<li>b</li>\n</ol>' },
    { "a nested list", "- a\n  - b", "<ul>\n<li>a\n<ul>\n<li>b</li>\n</ul></li>\n</ul>" },
    {
      "a list item of two paragraphs",
      "- a\n\n  b\n- c",
      "<ul>\n<li><p>a</p>\n<p>b</p></li>\n<li>c</li>\n</ul>",
    },
    {
      "a fenced code block, escaped",
      '```lua\nlocal a = "<x>"\n  b()\n```',
      '<pre class="code"><code class="language-lua">local a = &quot;&lt;x&gt;&quot;\n  b()</code></pre>',
    },
    { "a fenced code block without a language", "```\na\n```", '<pre class="code"><code>a</code></pre>' },
    {
      "the README's own parts left out",
      "a\n\n<!-- landing: skip -->\n\n> A note.\n\n<b>x</b>\n\n<!-- landing: end -->\n\nb",
      "<p>a</p>\n<p>b</p>",
    },
    { "a comment left out", "a\n\n<!-- a note for the README's editors -->\n\nb", "<p>a</p>\n<p>b</p>" },
  },
})

T["README element"]["renders"] = function(_, body, expected)
  local readme, errors = readme_of(body)
  eq(errors, nil)
  eq(assert(readme).sections[1].html, expected)
end

T["README: the model"] = function()
  local text = README_HEAD
    .. "\n\n<!-- landing: skip -->\n\n[![CI](https://x.org/ci.svg)](https://x.org/ci)\n\n<!-- landing: end -->"
    .. "\n\nMore intro.\n\n## Features\n\n### Walk the `tour`\n\nWalk it."
    .. '\n\n<details><summary>Watch the demo</summary>\n\n<img width="640" height="360" alt="A &amp; clip" src="https://x.org/a.gif" />'
    .. "\n\n</details>\n\n### And more\n\n- a\n- b\n\n## Quick start\n\n1. a\n\n<!-- landing: skip -->\n\n## Documentation\n\nb\n"
  local readme, errors = readme_parser.parse(text)
  eq(errors, nil)
  ---@cast readme site.Readme
  eq(readme.title, "duet.nvim")
  eq(readme.tagline, "The <em>tagline</em>.")
  eq(readme.caption, "The caption.")
  eq(readme.intro, { "<p>The intro.</p>", "<p>More intro.</p>" })
  eq(readme.hero, {
    src = "https://ksysoev.github.io/duet.nvim/demo/explain.gif",
    alt = "The hero",
    width = 1280,
    height = 720,
    line = 5,
  })
  local sections = vim.tbl_map(function(s)
    return { s.level, s.title, s.id, s.line, s.list, s.clip and s.clip.src or false }
  end, readme.sections)
  eq(sections, {
    { 2, "Features", "features", 19, false, false },
    { 3, "Walk the <code>tour</code>", "walk-the-tour", 21, false, "https://x.org/a.gif" },
    { 3, "And more", "and-more", 31, true, false },
    { 2, "Quick start", "quick-start", 36, true, false },
  })
  eq(readme.sections[2].html, "<p>Walk it.</p>")
  eq(readme.sections[2].clip, { src = "https://x.org/a.gif", alt = "A & clip", width = 640, height = 360, line = 27 })
end

T["README: fails on"] = MiniTest.new_set({
  parametrize = {
    { "a block quote", "a\n\n> b", { "README.md:15: a block quote, which the landing page cannot render" } },
    { "a table", "| a |\n| - |\n| b |", { "README.md:13: a table, which the landing page cannot render" } },
    { "a thematic break", "a\n\n---", { "README.md:15: a thematic break, which the landing page cannot render" } },
    {
      "an indented code block",
      "    a",
      { "README.md:13: an indented code block, which the landing page cannot render" },
    },
    { "an image", "a ![b](c.png)", { "README.md:13: image, which the landing page cannot render" } },
    {
      "a link with a title",
      '[a](b "c")',
      { "README.md:13: a link with a title, which the landing page cannot render" },
    },
    {
      "an unknown inline tag",
      "a\nb <b>c</b>",
      {
        "README.md:14: an HTML tag the landing page cannot render: <b>",
        "README.md:14: an HTML tag the landing page cannot render: </b>",
      },
    },
    {
      "an unknown HTML block",
      "<div>\na\n</div>",
      {
        "README.md:13: an HTML tag the landing page cannot render: <div>",
        "README.md:14: text in an HTML block, which the landing page cannot render: a",
        "README.md:15: an HTML tag the landing page cannot render: </div>",
      },
    },
    { "a <sub> not closed", "a <sub>b</sub> <sub>c", { "README.md:13: a <sub> with no </sub>" } },
    { "a </sub> with no <sub>", "a </sub>", { "README.md:13: a </sub> with no <sub>" } },
    {
      "an <img> not on the web",
      '<details>\n\n<img width="1" height="1" alt="a" src="demo/a.gif" />\n\n</details>',
      { "README.md:15: an <img> whose src is not an https:// URL, which the site cannot show: demo/a.gif" },
    },
    {
      "a level 4 heading",
      "#### a",
      { "README.md:13: a level 4 heading, which the landing page cannot render: ## and ### only" },
    },
    {
      "a clip outside a <details>",
      '<img width="1" height="1" alt="a" src="https://x.org/b.gif" />',
      {
        "README.md:13: a clip outside a <details>: the landing page shows a section's clip from its <details>",
      },
    },
    {
      "two clips in a section",
      table.concat({
        "<details><summary>a</summary>",
        "",
        '<img width="1" height="1" alt="a" src="https://x.org/b.gif" />',
        '<img width="1" height="1" alt="a" src="https://x.org/c.gif" />',
        "",
        "</details>",
      }, "\n"),
      { "README.md:16: a second clip in a section: its clip is the one at line 15" },
    },
    {
      "an <img> without its height",
      '<details>\n\n<img width="1" alt="a" src="https://x.org/b.gif" />\n\n</details>',
      {
        "README.md:15: an <img> without src, alt, width and height",
      },
    },
    {
      "an <img> with another attribute",
      '<details>\n\n<img width="1" height="1" alt="a" src="https://x.org/b.gif" class="c" />\n\n</details>',
      {
        "README.md:15: an <img> with class, which the landing page cannot render",
      },
    },
    {
      "a <details> not closed",
      "<details>\n\na",
      {
        "README.md:13: a <details> with no </details>",
        "README.md:15: a paragraph inside a <details>: a section's <details> holds its clip only",
      },
    },
    {
      "an unknown marker",
      "<!-- landing: hide -->",
      { "README.md:13: an unknown landing page marker <!-- landing: hide -->" },
    },
    {
      "an end with no skip",
      "<!-- landing: end -->",
      {
        "README.md:13: <!-- landing: end --> with no <!-- landing: skip --> before it",
      },
    },
    { "two sections with one id", "a\n\n## s", { 'README.md:15: a second section with the id "s", also at line 11' } },
  },
})

T["README: fails on"]["it, naming the line"] = function(_, body, expected)
  local readme, errors = readme_of(body)
  eq(readme, nil)
  eq(errors, expected)
end

T["README: fails without"] = MiniTest.new_set({
  parametrize = {
    { "a title", README_HEAD:gsub("^# duet.nvim\n", "", 1), "README.md:1: no title: a # heading" },
    { "a tagline", README_HEAD:gsub("%*%*The %*tagline%*%.%*%*\n", "", 1), "README.md:1: no tagline" },
    { "a hero clip", README_HEAD:gsub("<img [^\n]*\n", "", 1), "README.md:1: no hero clip" },
  },
})

T["README: fails without"]["it"] = function(_, head, err)
  local readme, errors = readme_parser.parse(head .. "\n\n## S\n\na\n")
  eq(readme, nil)
  errors = assert(errors, "no errors")
  eq({ errors[1], errors[1]:find(err, 1, true) == 1 }, { errors[1], true })
end

T["README: a link it cannot rewrite fails, naming the line"] = function()
  local readme, errors = readme_of("a\n\nb [c](https://x.org/c) and <https://x.org/d>\n- [e](https://x.org/e)", {
    link = function(url)
      if url == "https://x.org/c" then
        return "c.html"
      end
      return nil, "no page for " .. url
    end,
  })
  eq(readme, nil)
  eq(errors, { "README.md:15: no page for https://x.org/d", "README.md:16: no page for https://x.org/e" })
end

---@param body string the first section's body
---@return site.Doc doc
---@return site.Index index
local function landing_doc(body)
  local doc, index = build(help({ { "A", "duet-a", body }, { "B", "duet-b", "b" } }))
  return doc, index
end

T["landing link"] = MiniTest.new_set({
  parametrize = {
    { "a page of the site", "https://ksysoev.github.io/duet.nvim/a.html", "a.html" },
    { "a page's anchor", "https://ksysoev.github.io/duet.nvim/a.html#duet-review", "a.html#duet-review" },
    { "a heading's anchor", "https://ksysoev.github.io/duet.nvim/a.html#_options", "a.html#_options" },
    { "the site", "https://ksysoev.github.io/duet.nvim/", "index.html" },
    { "the site, no slash", "https://ksysoev.github.io/duet.nvim", "index.html" },
    { "a page with a query", "https://ksysoev.github.io/duet.nvim/a.html?x=1#duet-review", "a.html?x=1#duet-review" },
    { "an anchor as written", "https://ksysoev.github.io/duet.nvim/a.html#:Duet-x", "a.html#%3ADuet-x" },
    { "a file of the repo, from /", "/LICENSE", "https://github.com/ksysoev/duet.nvim/blob/main/LICENSE" },
    { "an index tag", "https://ksysoev.github.io/duet.nvim/#t-contents", "index.html#t-contents" },
    { "a file of the repo", "CONTRIBUTING.md", "https://github.com/ksysoev/duet.nvim/blob/main/CONTRIBUTING.md" },
    { "a file of the repo, from ./", "./doc/duet.txt", "https://github.com/ksysoev/duet.nvim/blob/main/doc/duet.txt" },
    { "another site", "https://x.org/a#b", "https://x.org/a#b" },
    { "mailto", "mailto:a@b.c", "mailto:a@b.c" },
    { "a page the site does not have", "https://ksysoev.github.io/duet.nvim/c.html", false, "no page c.html" },
    {
      "an anchor the page does not have",
      "https://ksysoev.github.io/duet.nvim/a.html#nope",
      false,
      "no anchor #nope on a.html",
    },
    { "a clip as a link", "https://ksysoev.github.io/duet.nvim/demo/a.gif", false, "no page demo/a.gif" },
    { "an anchor of the README", "#install", false, "a link to #install in the README" },
  },
})

T["landing link"]["goes"] = function(_, url, href, err)
  local _, index = landing_doc(LANDING_BODY .. "\nOptions ~\nText.")
  local got, why = landing.link(url, index)
  eq(got or false, href)
  eq({ why, why == nil and err == nil or (why or ""):find(err or "", 1, true) ~= nil }, { why, true })
end

-- A README with each kind of section: features with a clip and without, And more, the sections after.
local LANDING_README = README_HEAD
  .. "\n\n## Features\n\n### Walk\n\nWalk it. [More](https://ksysoev.github.io/duet.nvim/a.html#duet-review)"
  .. "\n\n### Review\n\nReview it.\n\n<details><summary>Watch the demo</summary>"
  .. '\n\n<img width="1280" height="720" alt="Review" src="https://ksysoev.github.io/duet.nvim/demo/review.gif" />'
  .. "\n\n</details>\n\n### And more\n\n- `show`\n\n## Requirements\n\n- Neovim\n\n## Install\n\n```vim\n:Rocks install duet.nvim\n```"
  .. "\n\n## Quick start\n\n1. `:Duet`\n"

---@param text string the README
---@param body? string|false the manual's first section (default LANDING_BODY)
---@return string|nil page
---@return string|nil err
local function landing_page(text, body)
  local doc, index = landing_doc(body or LANDING_BODY)
  local readme = assert(readme_parser.parse(text, {
    link = function(url)
      return landing.link(url, index)
    end,
  }))
  return html.index(doc, function(name, page)
    return tags.resolve(index, name, page)
  end, readme)
end

T["landing page"] = function()
  local page = assert(landing_page(LANDING_README))
  -- The intro, the hero, the features, the sections after them and the manual's, in order.
  eq(all(page, '<section class="([^"]+)"'), {
    "intro",
    "feature hero",
    "feature",
    "feature",
    "more-features",
    "part requirements",
    "part install",
    "part quick-start",
    "read-on",
  })
  eq(
    all(page, "<h2>([^<]+)</h2>"),
    { "Walk", "Review", "And more", "Requirements", "Install", "Quick start", "Read on" }
  )
  eq(
    page:find("<h1>duet.nvim</h1>\n" .. '<p class="tagline">The <em>tagline</em>.</p>\n<p>The intro.</p>', 1, true)
      ~= nil,
    true
  )
  -- The hero first and fetched first, the caption under it; a feature's clip beside its text,
  -- lazy-loaded; each with its alt text and size.
  eq(all(page, "<img [^>]*>"), {
    '<img src="https://ksysoev.github.io/duet.nvim/demo/explain.gif" alt="The hero" width="1280" height="720"'
      .. ' fetchpriority="high" decoding="async">',
    '<img src="https://ksysoev.github.io/duet.nvim/demo/review.gif" alt="Review" width="1280" height="720"'
      .. ' loading="lazy" decoding="async">',
  })
  eq(page:find('<figcaption class="demo-caption">The caption.</figcaption></figure>', 1, true) ~= nil, true)
  eq(page:find('<section class="feature" id="walk">\n<div class="text">', 1, true) ~= nil, true)
  eq(page:find('<section class="feature" id="review">\n<figure><img ', 1, true) ~= nil, true)
  -- The README's code block, the Install button's target, the link to the site made relative.
  eq(page:find('<code class="language-vim">:Rocks install duet.nvim</code>', 1, true) ~= nil, true)
  eq(page:find('<section class="part install" id="install">', 1, true) ~= nil, true)
  eq(page:find('<a class="button" href="#install">Install</a>', 1, true) ~= nil, true)
  eq(page:find('<a href="a.html#duet-review">More</a>', 1, true) ~= nil, true)
  -- Links: Getting started, the manual's first section, each section, the repo.
  eq(all(page, 'class="button primary" href="([^"]+)"'), { "a.html#duet-getting-started" })
  eq(page:find('<a class="button" href="a.html">Read the manual</a>', 1, true) ~= nil, true)
  eq(all(page, '<li><a href="([%w.]+)">'), { "a.html", "b.html" })
  eq(page:find('href="' .. landing.ROADMAP .. '"', 1, true) ~= nil, true)
  eq(page:find("early development", 1, true) ~= nil, true)
  eq(all(page, '(href="/)'), {})
  eq(all(page, '(src="/)'), {})
  -- The anchors of the tags before the first section stay on the index.
  eq(all(page, '<span id="([%w.-]+)"></span>'), { "t.txt", "t-contents" })
end

T["landing page: a ## section's clip is shown beside its text"] = function()
  local clip = '\n\n<details><summary>Watch</summary>\n\n<img width="2" height="1" alt="Needs" src="https://x.org/n.gif" />'
    .. "\n\n</details>\n"
  local page = assert(landing_page((LANDING_README:gsub("\n%- Neovim\n", "\n- Neovim" .. clip, 1))))
  local section = assert(page:match('<section class="feature" id="requirements">\n(.-)</section>'))
  eq(section:find('^<figure><img src="https://x.org/n.gif" alt="Needs" width="2" height="1" loading="lazy"'), 1)
  eq(section:find("<h2>Requirements</h2>", 1, true) ~= nil, true)
end

T["landing page: fails without"] = MiniTest.new_set({
  parametrize = {
    { "the README's Install", (LANDING_README:gsub("## Install", "## Setup", 1)), false, "no section ## Install" },
    {
      "the Getting started tag",
      LANDING_README,
      LANDING_BODY:gsub("%*duet%-getting%-started%*", "", 1),
      "*duet-getting-started*",
    },
  },
})

T["landing page: fails without"]["it"] = function(_, text, body, err)
  local page, got = landing_page(text, body)
  eq(page, nil)
  eq({ got, (got or ""):find(err, 1, true) ~= nil }, { got, true })
end

-- The clips the README shows that CI does not render yet, as they have no fixture: they keep their
-- user-attachments URL until they do.
local WAITING_FOR_FIXTURE = {}

T["landing page: each clip of the README is one CI renders"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local srcs = all(readme, '<img [^>]*src="([^"]+)"')
  eq(#srcs, 3)
  for _, src in ipairs(srcs) do
    local key = src:match("^" .. vim.pesc(landing.DEMO_URL) .. "([%w-]+)%.gif$")
    local fixture = key and vim.uv.fs_stat("demo/fixtures/" .. key .. "/fixture.json") ~= nil
    if key then
      -- Served from Pages, where the Site workflow puts the GIF it renders from the clip's tape and
      -- fixture (demo/render.sh: every clip that has one).
      eq({ key, fixture }, { key, true })
      local tape = table.concat(vim.fn.readfile("demo/" .. key .. ".tape"), "\n")
      eq({ key, tape:find("\nOutput demo/out/" .. key .. ".gif\n", 1, true) ~= nil }, { key, true })
    else
      -- Not on Pages yet: CI renders it once it has a fixture, and then it leaves this list.
      eq({ src, WAITING_FOR_FIXTURE[src] == true }, { src, true })
      eq({ src, src:find("^https://github%.com/user%-attachments/assets/") ~= nil }, { src, true })
    end
  end
end

T["the README: its sections"] = function()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local headings = all(readme, "\n(##+ [^\n]+)")
  eq(headings, {
    "## Features",
    "### Explain",
    "### Review loop",
    "### Plan review",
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

T["the README: its lazy.nvim spec maps the few keys"] = function()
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
    { "<leader>ao", "<Plug>(duet-note-add)", { "n", "x" } },
    { "<leader>a]", "<Plug>(duet-note-next)", "n" },
    { "<leader>a[", "<Plug>(duet-note-prev)", "n" },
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

---Run scripts/site.lua into `out` (default a new directory), on `help_file` and `readme` when
---given.
---@param help_file? string
---@param out? string
---@param readme? string
---@return vim.SystemCompleted result
---@return string out the output directory
local function run_script(help_file, out, readme)
  out = out or h.tmp_dir() .. "/site"
  local cmd = { vim.v.progpath, "--clean", "-l", "scripts/site.lua", out }
  if help_file or readme then
    cmd[#cmd + 1] = help_file or "doc/duet.txt"
  end
  if readme then
    cmd[#cmd + 1] = readme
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
  eq(numbered, 20)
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

  -- The landing page, from the README: the hero, the four features (a clip beside each but the
  -- hero's), And more, the README's sections after them and Read on; the README's install snippets;
  -- none of its own parts (badges, the early-development note but the footer's, the pointers to
  -- the documentation and the contributing guide). Every local link has its page and anchor.
  local index_html = table.concat(vim.fn.readfile(out .. "/index.html"), "\n")
  eq(all(index_html, '<section class="([^"]+)"'), {
    "intro",
    "feature hero",
    "feature",
    "feature",
    "feature",
    "more-features",
    "part requirements",
    "part install",
    "part quick-start",
    "read-on",
  })
  eq(all(index_html, "<h2>([^<]+)</h2>"), {
    "Explain",
    "Review loop",
    "Plan review",
    "And more",
    "Requirements",
    "Install",
    "Quick start",
    "Read on",
  })
  local clips = all(index_html, '<img src="https://ksysoev%.github%.io/duet%.nvim/demo/([%w-]+)%.gif"')
  eq(clips, { "explain", "review", "plan" })
  for _, id in ipairs({ "review-loop", "plan-review" }) do
    eq(
      { id, index_html:find('<section class="feature" id="' .. id .. '">\n<figure><img ', 1, true) ~= nil },
      { id, true }
    )
  end
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local lazy = assert(readme:match("\n## Install\n.-```lua\n(.-)\n```"))
  eq(index_html:find('<code class="language-lua">' .. html.escape(lazy) .. "</code>", 1, true) ~= nil, true)
  eq(index_html:find('<code class="language-vim">:Rocks install duet.nvim</code>', 1, true) ~= nil, true)
  for _, gone in ipairs({ "badge.svg", "img.shields.io", "Early development", "CONTRIBUTING.md", "Documentation" }) do
    eq({ gone, index_html:find(gone, 1, true) }, { gone, nil })
  end
  eq(#all(index_html, "early development"), 1)
  local hrefs_of_index = all(index_html, 'href="([^"]+)"')
  eq(vim.tbl_contains(hrefs_of_index, "commands.html#%3ADuet-explain"), true)
  -- Getting started is a page of its own, the landing page's first button.
  eq(all(index_html, 'class="button primary" href="([^"]+)"'), { "getting-started.html#duet-getting-started" })
  eq(vim.fn.filereadable(out .. "/getting-started.html"), 1)
  -- Each link of the README to the web manual has its page and anchor in the build (the clips
  -- are not part of it: the test of the clips checks those).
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

T["the script builds the landing page from the README it is given"] = function()
  local dir = h.tmp_dir()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local sentence = "Step through with `]s` and `[s`, annotate as you go"
  eq(readme:find(sentence, 1, true) ~= nil, true)
  h.write_file(dir, "README.md", (readme:gsub(vim.pesc(sentence), "Step through the tour, annotate as you go", 1)))
  local result, out = run_script(nil, nil, dir .. "/README.md")
  eq({ result.code, result.stderr }, { 0, "" })
  local index_html = table.concat(vim.fn.readfile(out .. "/index.html"), "\n")
  eq(index_html:find("Step through the tour, annotate as you go", 1, true) ~= nil, true)
  eq(index_html:find("Step through with", 1, true), nil)
end

T["the script fails on a README it cannot render, naming the lines, writing nothing"] = function()
  local dir = h.tmp_dir()
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local lines = vim.split(readme, "\n")
  local walk = vim.fn.index(lines, "### Explain") + 1
  readme = readme:gsub("commands%.html#%%3ADuet%-explain", "commands.html#nope", 1)
  readme = readme:gsub("\n### Explain\n", "\n### Explain\n\n> A note.\n", 1)
  local file = dir .. "/README.md"
  h.write_file(dir, "README.md", readme)
  local result, out = run_script(nil, nil, file)
  eq(result.code, 1)
  local link_line = vim.fn.index(
    vim.split(readme, "\n"),
    "[More in the manual](https://ksysoev.github.io/duet.nvim/commands.html#nope)"
  ) + 1
  eq(vim.split(vim.trim(result.stderr), "\n"), {
    ("%s:%d: a block quote, which the landing page cannot render"):format(file, walk + 2),
    ("%s:%d: no anchor #nope on commands.html for the link https://ksysoev.github.io/duet.nvim/commands.html#nope"):format(
      file,
      link_line
    ),
    "site: 2 error(s), nothing written",
  })
  eq(vim.fn.isdirectory(out), 0)
end

T["the script removes the pages an earlier build had, and nothing else"] = function()
  local dir = h.tmp_dir()
  h.write_file(dir, "t.txt", help({ { "A", "duet-a", LANDING_BODY } }))
  h.write_file(dir, "README.md", (LANDING_README:gsub("%(https://ksysoev%.github%.io/[^)]*%)", "(https://x.org/)")))
  local out = dir .. "/site"
  h.write_file(out, "old.html", "<p>a section since renamed</p>")
  h.write_file(out, "a.html", "<p>stale</p>")
  h.write_file(out, "notes.txt", "kept")
  local result = run_script(dir .. "/t.txt", out, dir .. "/README.md")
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
  h.write_file(dir, "README.md", (LANDING_README:gsub("%(https://ksysoev%.github%.io/[^)]*%)", "(https://x.org/)")))
  local result, out = run_script(file, nil, dir .. "/README.md")
  eq(result.code, 1)
  eq(vim.split(vim.trim(result.stderr), "\n"), {
    file .. ":11: no target for |nope|",
    file .. ":12: duplicate tag *duet-a*, also at line 9",
    "site: 2 error(s), nothing written",
  })
  eq(vim.fn.isdirectory(out), 0)
end

return T
