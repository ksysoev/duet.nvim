-- Unit tests of duet.review.markdown (issue #575), in process: the rows render() gives a
-- explanation's note or a group's summary, with Neovim's markdown_inline parser. Each row is
-- written `<text>|<group>` per run (nested spans: `<text>|<outer>,<inner>`), the runs joined by
-- `+` (a run in the base group: no `|`).
-- How the markers draw them is in tests/test_explain_markers.lua, the explanation as a user
-- sees it in tests/e2e/test_explain_markdown.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

---The rows of `lines` at `width`, written as text.
---@param lines string[]
---@param width integer
---@return string[]
local function rows(lines, width)
  local out = assert(require("duet.review.markdown").render(lines, width))
  return vim.tbl_map(function(row)
    return table.concat(
      vim.tbl_map(function(run)
        local groups = type(run[2]) == "table" and table.concat(run[2], ",") or run[2]
        return groups and (run[1] .. "|" .. groups) or run[1]
      end, row),
      "+"
    )
  end, out)
end

---The text shown of each row of `lines` at `width`.
---@param lines string[]
---@param width integer
---@return string[]
local function texts(lines, width)
  return vim.tbl_map(function(row)
    return table.concat(vim.tbl_map(function(run)
      return run[1]
    end, row))
  end, assert(require("duet.review.markdown").render(lines, width)))
end

T["render()"] = MiniTest.new_set({
  parametrize = {
    { "an empty body: no rows", {}, 40, {} },
    { "an empty line, and one of white space", { "", "   " }, 40, { "", "" } },
    {
      "code and bold, the markers hidden",
      { "Calls `parse()` and **checks the length**." },
      80,
      { "Calls +parse()|DuetMarkdownCode+ and +checks the length|DuetMarkdownStrong+." },
    },
    {
      "italic with * and _, strikethrough, a link's label without its URL",
      { "An *it* _u_ ~~old~~ [the docs](https://example.com/x) end" },
      80,
      {
        "An +it|DuetMarkdownItalic+ +u|DuetMarkdownItalic+ +old|DuetMarkdownStrike+ "
          .. "+the docs|DuetMarkdownLink+ end",
      },
    },
    {
      "nested bold and italic: both groups, the outer first",
      { "***both***" },
      40,
      { "both|DuetMarkdownItalic,DuetMarkdownStrong" },
    },
    {
      "code in bold: bold, then code over it",
      { "**see `x` now**" },
      40,
      { "see |DuetMarkdownStrong+x|DuetMarkdownStrong,DuetMarkdownCode+ now|DuetMarkdownStrong" },
    },
    {
      "bold in a link's label: the link, then bold",
      { "[a **b**](u) c" },
      40,
      { "a |DuetMarkdownLink+b|DuetMarkdownLink,DuetMarkdownStrong+ c" },
    },
    {
      "&nbsp;: a no-break space, not a place to wrap at",
      { "aaaa&nbsp;bbbb cc" },
      10,
      { "aaaa\194\160bbbb", "cc" },
    },
    {
      "a tab after a bullet: spaces of its width",
      { "-\talpha beta gamma" },
      14,
      { "-       alpha", "        beta", "        gamma" },
    },
    {
      "invalid UTF-8: each stray byte a character of its own",
      { "a \128b \255 c" },
      40,
      { "a \128b \255 c" },
    },
    {
      "a backtick span with a * in it: code, the * shown",
      { "Run `a * b` here" },
      40,
      { "Run +a * b|DuetMarkdownCode+ here" },
    },
    {
      "reference, shortcut and collapsed links and brackets: as written",
      { "see items[i], [1], [text][ref], [coll][]", "- [ ] todo" },
      80,
      { "see items[i], [1], [text][ref], [coll][]", "- [ ] todo" },
    },
    {
      "an inline link with a title and an image: their label alone",
      { 'a [b](u "title") c ![alt](i.png) d' },
      80,
      { "a +b|DuetMarkdownLink+ c +alt|DuetMarkdownLink+ d" },
    },
    {
      "a line that starts with a code span of three backticks: not a fence",
      { "```code``` here **b**", "after" },
      40,
      { "code|DuetMarkdownCode+ here +b|DuetMarkdownStrong", "after" },
    },
    {
      "backslash escapes without the backslash, entities as their character",
      { "a \\* b \\_c\\_ &lt;tag&gt; &amp; d" },
      80,
      { "a * b _c_ <tag> & d" },
    },
    { "an unclosed marker: as written", { "**not closed" }, 40, { "**not closed" } },
    { "an unclosed backtick: as written", { "a `b c" }, 40, { "a `b c" } },
    {
      "multi-byte characters in a span",
      { "**héllo wörld** and `日本語`" },
      40,
      { "héllo wörld|DuetMarkdownStrong+ and +日本語|DuetMarkdownCode" },
    },
    {
      "bold inside a list item, the bullet as written",
      { "- one **two** three", "* four", "+ five", "1. six **x**" },
      40,
      {
        "- one +two|DuetMarkdownStrong+ three",
        "* four",
        "+ five",
        "1. six +x|DuetMarkdownStrong",
      },
    },
    {
      "a long list item: its rows after the first under its text",
      { "- alpha beta gamma delta epsilon zeta", "  - nested item that wraps too" },
      16,
      {
        "- alpha beta",
        "  gamma delta",
        "  epsilon zeta",
        "  - nested item",
        "    that wraps",
        "    too",
      },
    },
    {
      "a numbered item's hanging indent: the number's width",
      { "10. alpha beta gamma delta" },
      14,
      { "10. alpha beta", "    gamma", "    delta" },
    },
    {
      "a bold span across the width: split, both pieces bold",
      { "one **two three four** five" },
      12,
      { "one +two|DuetMarkdownStrong", "three four|DuetMarkdownStrong", "five" },
    },
    {
      "a bold span across the width, a space in it on the row",
      { "one **two three four** five" },
      14,
      { "one +two three|DuetMarkdownStrong", "four|DuetMarkdownStrong+ five" },
    },
    {
      "a fenced block as written, fences included",
      { "Before **b**", "```lua", "local x = **y**", "```", "After *i*" },
      40,
      { "Before +b|DuetMarkdownStrong", "```lua", "local x = **y**", "```", "After +i|DuetMarkdownItalic" },
    },
    {
      "a fence opened on a list item's line: the block not parsed",
      { "- ```lua", "  local x = **y**", "  ```", "**b**" },
      40,
      { "- ```lua", "  local x = **y**", "  ```", "b|DuetMarkdownStrong" },
    },
    {
      "a fenced diagram: each line as written, its inner and leading spaces kept (#576)",
      { "```", "+-----+    +-----+", "| a   |--->|  b  |", "   **x**   `y`", "```" },
      40,
      { "```", "+-----+    +-----+", "| a   |--->|  b  |", "   **x**   `y`", "```" },
    },
    {
      "a fenced line: its tabs to stops of four columns, its trailing blanks dropped",
      { "~~~", "\tx\ty  ", "ab\tc", "abcde\tf", "~~~" },
      40,
      { "~~~", "    x   y", "ab  c", "abcde   f", "~~~" },
    },
    {
      "a fenced line wider than the width: cut into rows of the width, its spaces kept",
      { "```", "aaa   bbb   ccc dd", "\tx\ty", "```" },
      8,
      { "```", "aaa   bb", "b   ccc ", "dd", "    x   ", "y", "```" },
    },
    {
      "an unclosed fence: as written to the end",
      { "~~~", "**a**", "- b" },
      40,
      { "~~~", "**a**", "- b" },
    },
    {
      "a line's indent kept on each of its rows",
      { "  indented *it* and more words" },
      14,
      { "  indented +it|DuetMarkdownItalic", "  and more", "  words" },
    },
    {
      "a word wider than the width: cut by characters, its group kept",
      { "**abcdefghij** x" },
      4,
      { "abcd|DuetMarkdownStrong", "efgh|DuetMarkdownStrong", "ij|DuetMarkdownStrong+ x" },
    },
  },
})

T["render()"]["draws a line's inline markdown"] = function(_, lines, width, want)
  eq(rows(lines, width), want)
end

T["render() of whole texts"] = MiniTest.new_set()

T["render() of whole texts"]["text without markdown: the rows of duet.buf.wrap()"] = function()
  local wrap = require("duet.buf").wrap
  local cases = {
    "one two three four five six seven",
    "  indented line with a few words in it",
    "abcdefghijklmnop qr",
    "ééé ü 日本語 テキスト",
    "a\ttab and  two  spaces",
    "",
    "   ",
  }
  for _, line in ipairs(cases) do
    for _, width in ipairs({ 1, 4, 9, 20, 80 }) do
      eq({ line, width, texts({ line }, width) }, { line, width, wrap(line, width) })
      eq(#vim.tbl_filter(function(row)
        return #row ~= 1 or row[1][2] ~= nil
      end, assert(require("duet.review.markdown").render({ line }, width))), 0)
    end
  end
end

T["render() of whole texts"]["a long token: cut in one pass, fast, rows as wide as the width"] = function()
  local token = ("abcdefghij"):rep(500)
  local got = texts({ "x **" .. token .. "** y" }, 37)
  eq((table.concat(got, ""):gsub(" ", "")), "x" .. token .. "y")
  eq(got[1], "x")
  for i = 2, #got - 1 do
    eq({ i, #got[i] }, { i, 37 })
  end
  eq(#got[#got] <= 37, true)
  -- In one pass: a token 8 times longer takes about 8 times as long (a cut that measures each
  -- candidate length: 64 times and more). A ratio, not a time, so a slow runner or the line
  -- coverage hook (DUET_COVERAGE) does not fail it; the best of 3 runs each, against noise.
  ---@param n integer
  ---@return number
  local function best(n)
    local line = { "x **" .. ("abcdefghij"):rep(n) .. "** y" }
    local least = math.huge
    for _ = 1, 3 do
      local start = vim.uv.hrtime()
      texts(line, 37)
      least = math.min(least, vim.uv.hrtime() - start)
    end
    return least
  end
  local ratio = best(1600) / best(200)
  eq({ "linear", ratio < 30, ratio }, { "linear", true, ratio })
end

T["render() of whole texts"]["a long fenced line: cut in one pass, fast, its spaces kept"] = function()
  local line = ("ab  cd    "):rep(500)
  local got = texts({ "```", line, "```" }, 37)
  eq(table.concat(vim.list_slice(got, 2, #got - 1), ""), (line:gsub("%s+$", "")))
  for i = 2, #got - 2 do
    eq({ i, #got[i] }, { i, 37 })
  end
  -- In one pass: a line 8 times longer takes about 8 times as long (a cut that measures each
  -- candidate length: 64 times and more). A ratio, the best of 3 runs each, as above.
  ---@param n integer
  ---@return number
  local function best(n)
    local lines = { "```", ("ab  cd    "):rep(n), "```" }
    local least = math.huge
    for _ = 1, 3 do
      local start = vim.uv.hrtime()
      texts(lines, 37)
      least = math.min(least, vim.uv.hrtime() - start)
    end
    return least
  end
  local ratio = best(1600) / best(200)
  eq({ "linear", ratio < 30, ratio }, { "linear", true, ratio })
end

T["render() of whole texts"]["a stray continuation byte after a space: a word of its own"] = function()
  eq(texts({ "a \128 b" }, 3), { "a", "\128", "b" })
end

T["render() of whole texts"]["no row wider than the width"] = function()
  local lines = {
    "Calls `parse()` and **checks the length of every line** before *it* goes on.",
    "- an item with **a bold span that runs long** and ~~struck text~~",
    "  1. a [link label here](https://example.com) in a nested item",
    "**héllo wörld** 日本語のテキスト `code span`",
  }
  for _, width in ipairs({ 8, 12, 17, 23, 30, 41 }) do
    for _, text in ipairs(texts(lines, width)) do
      eq({ width, text, vim.fn.strdisplaywidth(text) <= width }, { width, text, true })
    end
  end
end

T["to_lines()"] = MiniTest.new_set({
  parametrize = {
    { "no rows: no lines, no spans", {}, {}, {} },
    { "plain runs: their text joined, no spans", { { { "ab" }, { "c" } }, { { "" } } }, { "abc", "" }, {} },
    {
      "a run in a group: a span of depth 1 at its byte columns",
      { { { "é " }, { "bold", "DuetMarkdownStrong" }, { "." } } },
      { "é bold." },
      { { 0, 3, 7, "DuetMarkdownStrong", 1 } },
    },
    {
      "nested groups: one span each, the outermost first, deeper ones above it",
      { { { "x " }, { "y", { "DuetMarkdownLink", "DuetMarkdownStrong" } } }, { { "z", { "DuetMarkdownCode" } } } },
      { "x y", "z" },
      {
        { 0, 2, 3, "DuetMarkdownLink", 1 },
        { 0, 2, 3, "DuetMarkdownStrong", 2 },
        { 1, 0, 1, "DuetMarkdownCode", 1 },
      },
    },
    {
      "an empty run in a group: no span",
      { { { "", "DuetMarkdownCode" }, { "a" }, { "", { "DuetMarkdownLink", "DuetMarkdownStrong" } } } },
      { "a" },
      {},
    },
  },
})

T["to_lines()"]["gives the rows' text as lines and their spans"] = function(_, rows_in, want_lines, want_spans)
  local lines, spans = require("duet.review.markdown").to_lines(rows_in)
  eq({ lines, spans }, { want_lines, want_spans })
end

T["to_lines()"]["of render()'s rows: the text shown, each span over the text it highlights"] = function()
  local md = require("duet.review.markdown")
  local lines, spans = md.to_lines(assert(md.render({ "Calls `parse()` and **checks it**." }, 20)))
  eq(lines, { "Calls parse() and", "checks it." })
  eq(spans, { { 0, 6, 13, "DuetMarkdownCode", 1 }, { 1, 0, 9, "DuetMarkdownStrong", 1 } })
end

T["draw_parts()"] = MiniTest.new_set()

T["draw_parts()"]["each part apart: plain ones through `plain`, a fence one leaves open closed at its end"] = function()
  local md = require("duet.review.markdown")
  local lines, spans = md.draw_parts(
    {
      { text = "Title *.lua and *.vim", markdown = false },
      { text = "\nCheck:\n```\n", markdown = true },
      { text = "", markdown = false },
      { text = "**bold** here", markdown = true },
    },
    30,
    function(line)
      return { "<" .. line .. ">" }
    end
  )
  eq(lines, { "<Title *.lua and *.vim>", "Check:", "```", "<>", "bold here" })
  eq(spans, { { 4, 0, 4, "DuetMarkdownStrong", 1 } })
end

T["render_logged()"] = MiniTest.new_set()

T["render_logged()"]["render()'s rows; a failure gives nil, logged the first time only"] = function()
  local md = require("duet.review.markdown")
  eq(md.render_logged({ "**a**" }, 20), md.render({ "**a**" }, 20))
  local log = require("duet.log")
  local warned = {}
  ---@param fmt string
  ---@param ... any
  local function record(fmt, ...)
    warned[#warned + 1] = fmt:format(...)
  end
  ---@return nil
  ---@return string
  local function none()
    return nil, "none"
  end
  local warn = log.warn
  log.warn = record
  local add = vim.treesitter.language.add
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = none
  local first = md.render_logged({ "**a**" }, 20)
  local second = md.render_logged({ "**b**" }, 20)
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = add
  log.warn = warn
  eq({ first, second, warned }, {
    nil,
    nil,
    { "markdown: drawn as plain text: markdown: no markdown_inline parser: none" },
  })
end

T["render() without the parser"] = MiniTest.new_set({
  parametrize = {
    {
      "language.add() gives nil and why",
      function()
        return nil, "no parser for 'markdown_inline' language"
      end,
      "markdown: no markdown_inline parser: no parser for 'markdown_inline' language",
    },
    {
      "language.add() throws",
      function()
        error("boom", 0)
      end,
      "markdown: no markdown_inline parser: boom",
    },
  },
})

T["render() without the parser"]["nil and why"] = function(_, stub, want)
  local add = vim.treesitter.language.add
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = stub
  local ok, out, err = pcall(require("duet.review.markdown").render, { "**a**" }, 20)
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = add
  eq({ ok, out, err }, { true, nil, want })
end

---The bytes of `text` that hidden() gives, in order.
---@param text string
---@return integer[]
---@param query_only? boolean
local function hidden(text, query_only)
  local set = assert(require("duet.review.markdown").hidden(text, query_only))
  local out = vim.tbl_keys(set)
  table.sort(out)
  return out
end

-- An explanation's page (#745) counts a line's width as shown: the bytes render() hides.
T["hidden()"] = MiniTest.new_set({
  parametrize = {
    { "no markdown: none", "plain text", {} },
    { "emphasis: its markers", "a **b** c", { 3, 4, 6, 7 } },
    { "a code span: its backticks", "`x`", { 1, 3 } },
    { "an inline link: all but its label", "[ab](u)", { 1, 4, 5, 6, 7 } },
    { "a reference link: none", "[1] and x[i]", {} },
    { "an escape: its backslash", "\\*a", { 1 } },
    { "an entity: its text but the first byte", "&lt;", { 2, 3, 4 } },
  },
})

T["hidden()"]["%s"] = function(_, text, want)
  eq(hidden(text), want)
end

-- The page's treesitter highlighting conceals as Neovim's query does, without duet's overrides:
-- a reference or shortcut link's brackets hidden, an escape's backslash as the query does (shown up
-- to 0.12, hidden from 0.13).
T["hidden() as the query conceals"] = MiniTest.new_set({
  parametrize = {
    { "a shortcut link's brackets hidden", "use items[i] here", {}, { 10, 12 } },
    { "reference links: their brackets", "[1] and x[i]", {}, { 1, 3, 10, 12 } },
    {
      "emphasis and an inline link: as render()",
      "**a** [b](u)",
      { 1, 2, 4, 5, 7, 9, 10, 11, 12 },
      { 1, 2, 4, 5, 7, 9, 10, 11, 12 },
    },
    { "an inline link's title shown", 'a [b](u "t") c', { 3, 5, 6, 7, 8, 9, 10, 11, 12 }, { 3, 5, 6, 7, 12 } },
  },
})

T["hidden() as the query conceals"]["%s"] = function(_, text, duet, query)
  eq({ hidden(text), hidden(text, true) }, { duet, query })
end

T["hidden() as the query conceals"]["an escape's backslash: hidden by duet, as the query does on the page"] = function()
  local text = "use \\*ptr here"
  eq({ hidden(text), hidden(text, true) }, { { 5 }, h.query_hides_escape() and { 5 } or {} })
end

T["hidden()"]["the shown bytes are render()'s text"] = function()
  local text = "See **the parser**, `parse()` and [the docs](https://example.com/x) first."
  local set = assert(require("duet.review.markdown").hidden(text))
  local shown = {} ---@type string[]
  for i = 1, #text do
    if not set[i] then
      shown[#shown + 1] = text:sub(i, i)
    end
  end
  eq(table.concat(shown), texts({ text }, 200)[1])
end

T["hidden()"]["without the parser: nil and why"] = function()
  local add = vim.treesitter.language.add
  local function none()
    return nil, "none"
  end
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = none
  local ok, out, err = pcall(require("duet.review.markdown").hidden, "**a**")
  -- selene: allow(incorrect_standard_library_use)
  vim.treesitter.language.add = add
  eq({ ok, out, err }, { true, nil, "markdown: no markdown_inline parser: none" })
end

T["fence_open()"] = MiniTest.new_set({
  parametrize = {
    { "backticks with an info string", "```lua  ", { "`", 3, 0 } },
    { "tildes, indented", "  ~~~~ Mermaid x", { "~", 4, 2 } },
    { "after a bullet", "  - ```mermaid", { "`", 3, 4 } },
    { "after a number", "10. ~~~", { "~", 3, 4 } },
    { "a backtick in the info string", "```a`b", {} },
    { "two backticks", "``x", {} },
    { "text", "graph TD", {} },
  },
})

T["fence_open()"]["%s"] = function(_, line, want)
  eq({ require("duet.review.markdown").fence_open(line) }, want)
end

T["define_highlights()"] = MiniTest.new_set()

T["define_highlights()"]["links each group by default; a user's definition wins"] = function()
  local md = require("duet.review.markdown")
  vim.api.nvim_set_hl(0, "DuetMarkdownStrong", { fg = "#ff0000" })
  md.define_highlights()
  eq(vim.api.nvim_get_hl(0, { name = "DuetMarkdownStrong" }).fg, 0xff0000)
  for group, link in pairs(md.GROUPS) do
    if group ~= "DuetMarkdownStrong" then
      eq({ group, vim.api.nvim_get_hl(0, { name = group }).link }, { group, link })
    end
  end
end

return T
