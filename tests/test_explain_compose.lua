-- Unit tests of duet.review.explain.compose (issue #745), in process: the lines of an
-- explanation's page from the parts of its description. Each case gives the parts, the options
-- and the lines expected, each written `<width>|<line>` (its width as shown; a line the markdown
-- hides has width 0). The page as a user sees it is in tests/e2e/test_explain_diagrams.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

---The page of `parts`, its lines written `<width>|<line>`, and the rest of it.
---@param parts duet.markdown.Part[]
---@param opts table width, markdown (default true), hide_fences (default true), results (default {})
---@return string[] lines
---@return duet.explain.PageLines page
local function compose(parts, opts)
  local page = require("duet.review.explain.compose").lines(parts, {
    width = opts.width or 30,
    markdown = opts.markdown ~= false,
    hide_fences = opts.hide_fences ~= false,
    results = opts.results or {},
  })
  local out = {} ---@type string[]
  for i, line in ipairs(page.lines) do
    out[i] = ("%d|%s"):format(page.widths[i], line)
  end
  return out, page
end

---A part of the agent's markdown.
---@param text string|string[]
---@param diagrams? boolean
---@return duet.markdown.Part
local function md(text, diagrams)
  if type(text) == "table" then
    text = table.concat(text, "\n")
  end
  return { text = text, markdown = true, diagrams = diagrams }
end

T["lines(): the agent's markdown"] = MiniTest.new_set({
  parametrize = {
    {
      "a paragraph wrapped at word boundaries, the white space between two words of a row kept",
      { md("one two three  four five six   seven eight nine ten") },
      20,
      { "19|one two three  four", "16|five six   seven", "14|eight nine ten" },
    },
    {
      "a code span's run of spaces kept, the gap at a row break dropped",
      { md("call `a    b` now then") },
      14,
      { "11|call `a    b`", "8|now then" },
    },
    {
      "tabs expanded to stops of 4 (as a description's) before the widths: no window's 'tabstop'",
      { md({ "a\tb c d", "```", "\tx", "```" }) },
      20,
      { "9|a   b c d", "0|```", "5|    x", "0|```" },
    },
    {
      "a table without a leading pipe: its rows as written, to its blank line",
      {
        md({
          "name | what it is for here",
          "--- | :---:",
          "x | the longest cell of all of them",
          "",
          "after the table",
        }),
      },
      12,
      {
        "26|name | what it is for here",
        "11|--- | :---:",
        "35|x | the longest cell of all of them",
        "0|",
        "9|after the",
        "5|table",
      },
    },
    {
      "a paragraph line with a pipe, no delimiter row under it: wrapped",
      { md({ "a | b c d e", "f" }) },
      6,
      { "5|a | b", "5|c d e", "1|f" },
    },
    {
      "widths as shown: emphasis, a code span and a link's URL hidden, a span kept across rows",
      { md("See **two words** and `x()` in [the docs](https://example.com/a/b) now.") },
      20,
      { "17|See **two words** and", "20|`x()` in [the docs](https://example.com/a/b) now." },
    },
    {
      "a list item's further rows under its text, a nested item's under its own",
      { md({ "- one two three four five", "  - six seven eight nine ten", "10. eleven twelve thirteen" }) },
      16,
      {
        "15|- one two three",
        "11|  four five",
        "13|  - six seven",
        "14|    eight nine",
        "7|    ten",
        "10|10. eleven",
        "10|    twelve",
        "12|    thirteen",
      },
    },
    {
      "a paragraph line under a list item keeps its indent on every row",
      { md({ "1. First:", "   which shows the call path" }) },
      16,
      { "9|1. First:", "14|   which shows", "16|   the call path" },
    },
    {
      "a block quote: each row after its prefix",
      { md("> one two three four five") },
      12,
      { "9|> one two", "12|> three four", "6|> five" },
    },
    {
      "a heading, a table row, a thematic break and a setext underline as written",
      { md({ "## A heading wider than the width", "| a | b | c | d | e | f |", "---", "Title", "=====" }) },
      10,
      { "33|## A heading wider than the width", "25|| a | b | c | d | e | f |", "3|---", "5|Title", "5|=====" },
    },
    {
      "a word wider than the room: on a row of its own, not cut",
      { md("a https://example.com/a/very/long/path b") },
      12,
      { "1|a", "36|https://example.com/a/very/long/path", "1|b" },
    },
    {
      "blank lines kept, those at the start and the end left out",
      { md({ "", "one", "", "", "two", "" }) },
      20,
      { "3|one", "0|", "0|", "3|two" },
    },
  },
})

T["lines(): the agent's markdown"]["%s"] = function(_, parts, width, want)
  eq((compose(parts, { width = width })), want)
end

T["lines(): a wrapped row never starts another block"] = MiniTest.new_set({
  parametrize = {
    { "a dash would make a list item", "aaaa bbbb - cc", 10, { "4|aaaa", "9|bbbb - cc" } },
    { "a hash would make a heading", "aaaa bbbb ## cc", 10, { "4|aaaa", "10|bbbb ## cc" } },
    { "a number would make an ordered list", "aaaa bbbb 1. cc", 10, { "4|aaaa", "10|bbbb 1. cc" } },
    { "a quote marker", "aaaa bbbb >x cc", 10, { "4|aaaa", "10|bbbb >x cc" } },
    { "two starters: both go down with the word before", "aa bbbb - + cc", 10, { "2|aa", "8|bbbb - +", "2|cc" } },
    { "no word to move: the starter stays on its row", "aaaaaaaaa - b", 10, { "11|aaaaaaaaa -", "1|b" } },
    { "a word that only starts like one is fine", "aaaa bbbb -x #y 2.5", 10, { "9|aaaa bbbb", "9|-x #y 2.5" } },
    { "seven hashes are no heading", "aaaa bbbb ####### c", 10, { "9|aaaa bbbb", "9|####### c" } },
  },
})

T["lines(): a wrapped row never starts another block"]["%s"] = function(_, text, width, want)
  eq((compose({ md(text) }, { width = width })), want)
end

T["lines(): fenced blocks"] = MiniTest.new_set({
  parametrize = {
    {
      "as written, never wrapped, the fence lines hidden",
      { md({ "Code:", "```lua", "local x = 1 -- a long line of code", "```", "After." }) },
      { "5|Code:", "0|```lua", "34|local x = 1 -- a long line of code", "0|```", "6|After." },
    },
    {
      "one left open is closed at the part's end, the next part after it",
      { md({ "```", "**not bold**" }), { text = "Head", markdown = false } },
      { "0|```", "12|**not bold**", "0|```", "4|Head" },
    },
    {
      "a ```mermaid fence of a part without diagrams: as written",
      { md({ "```mermaid", "graph LR", "```" }) },
      { "0|```mermaid", "8|graph LR", "0|```" },
    },
  },
})

T["lines(): fenced blocks"]["%s"] = function(_, parts, want)
  eq((compose(parts, { width = 20 })), want)
end

-- Diagrams --------------------------------------------------------------------------------------

local FLOW = md({ "Flow:", "```mermaid", "graph LR", "A-->B", "```", "Done." }, true)

T["lines(): a diagram in its place"] = MiniTest.new_set({
  parametrize = {
    {
      "pending: rendering… in DuetDiagramHint",
      { FLOW },
      {},
      { "5|Flow:", "0|```", "10|rendering…", "0|```", "5|Done." },
      { { 2, 0, #"rendering…", "DuetDiagramHint" } },
      { { first = 2, count = 1 } },
    },
    {
      "rendered: its lines, never wrapped",
      { FLOW },
      { { lines = { "+------------------------+", "| A |---->| B |" } } },
      { "5|Flow:", "0|```", "26|+------------------------+", "15|| A |---->| B |", "0|```", "5|Done." },
      {},
      { { first = 2, count = 2 } },
    },
    {
      "failed: the reason on one line in DuetDiagramError, then the source",
      { FLOW },
      { { err = "diagrams: bad\ndiagram" } },
      { "5|Flow:", "0|```", "21|diagrams: bad diagram", "8|graph LR", "5|A-->B", "0|```", "5|Done." },
      { { 2, 0, #"diagrams: bad diagram", "DuetDiagramError" } },
      { { first = 2, count = 3 } },
    },
    {
      "in a list item: indented under it, the list goes on",
      { md({ "1. Flow:", "   ```mermaid", "   graph TD", "   ```", "   which shows it", "2. Next" }, true) },
      { { lines = { "+--+" } } },
      { "8|1. Flow:", "0|   ```", "7|   +--+", "0|   ```", "17|   which shows it", "7|2. Next" },
      {},
      { { first = 2, count = 1 } },
    },
    {
      "opened on a list item's line: the fence at the bullet's indent (the bullet an overlay)",
      { md({ "1. First", "2. ```mermaid", "   graph TD", "   ```" }, true) },
      {},
      { "8|1. First", "0|   ```", "13|   rendering…", "0|   ```" },
      { { 2, 3, 3 + #"rendering…", "DuetDiagramHint" } },
      { { first = 2, count = 1 } },
    },
    {
      "two diagrams, each at its place and by its index; a fence longer than a backtick run",
      { md({ "```mermaid", "a", "```", "Then:", "```mermaid", "b", "```" }, true) },
      { [2] = { lines = { "x ``` y" } } },
      { "0|```", "10|rendering…", "0|```", "5|Then:", "0|````", "7|x ``` y", "0|````" },
      { { 1, 0, #"rendering…", "DuetDiagramHint" } },
      { { first = 1, count = 1 }, { first = 5, count = 1 } },
    },
  },
})

T["lines(): a diagram in its place"]["%s"] = function(_, parts, results, want, want_hls, want_blocks)
  local lines, page = compose(parts, { width = 20, results = results })
  eq(lines, want)
  eq(page.hls, want_hls)
  eq(page.blocks, want_blocks)
end

T["lines(): a diagram on a list item's line: its bullet drawn over its first row"] = function()
  local _, page = compose({ md({ "- a", "  - ```mermaid", "    graph TD", "    ```" }, true) }, {})
  eq(page.lines, { "- a", "    ```", "    rendering…", "    ```" })
  eq(page.overlays, { { row = 2, col = 2, text = "-", hl = "@markup.list" } })
  -- Not on an indent alone, nor with markdown off (the bullet is on the first row then).
  local _, plain = compose({ md({ "  ```mermaid", "  graph TD", "  ```" }, true) }, {})
  eq(plain.overlays, {})
  local _, off = compose({ md({ "- ```mermaid", "  graph TD", "  ```" }, true) }, { markdown = false })
  eq({ off.lines, off.overlays }, { { "- rendering…" }, {} })
end

T["lines(): each line's source line, shared by the rows wrapped from it and by a diagram's"] = function()
  local _, page = compose({
    { text = "Head", markdown = false },
    md({ "one two three", "```mermaid", "graph", "```", "end" }, true),
  }, { width = 8, results = { { lines = { "a", "b" } } } })
  eq(page.lines, { "Head", "one two", "three", "```", "a", "b", "```", "end" })
  eq(page.sources, { "1:1", "2:1", "2:1", "2:2", "2:2", "2:2", "2:2", "2:5" })
end

---The blocks the markdown parser reads in `lines` (the page's buffer), in order: its lists,
---list items, fenced and indented code blocks and tables.
---@param lines string[]
---@return string[]
local function blocks(lines)
  local parser = vim.treesitter.get_string_parser(table.concat(lines, "\n") .. "\n", "markdown")
  local out = {} ---@type string[]
  local kinds = {
    list = true,
    list_item = true,
    fenced_code_block = true,
    indented_code_block = true,
    pipe_table = true,
    block_quote = true,
    html_block = true,
  }
  ---@param node TSNode
  local function walk(node)
    for child in node:iter_children() do
      if kinds[child:type()] then
        out[#out + 1] = child:type()
      end
      walk(child)
    end
  end
  walk(parser:parse()[1]:root())
  return out
end

---The rows (1-based) of `lines` the markdown parser reads as a fence line (a fenced block's
---delimiter): those Neovim's query hides.
---@param lines string[]
---@return integer[]
local function fence_rows(lines)
  local parser = vim.treesitter.get_string_parser(table.concat(lines, "\n") .. "\n", "markdown")
  local out = {} ---@type integer[]
  ---@param node TSNode
  local function walk(node)
    for child in node:iter_children() do
      if child:type() == "fenced_code_block_delimiter" then
        local row = child:range()
        out[#out + 1] = row + 1
      end
      walk(child)
    end
  end
  walk(parser:parse()[1]:root())
  return out
end

---The rows (1-based) of `page` counted hidden: width 0 and not blank.
---@param page duet.explain.PageLines
---@return integer[]
local function hidden_rows(page)
  local out = {} ---@type integer[]
  for i, line in ipairs(page.lines) do
    if page.widths[i] == 0 and line ~= "" then
      out[#out + 1] = i
    end
  end
  return out
end

T["lines(): a part not markdown"] = MiniTest.new_set()

T["lines(): a part not markdown"]["its lines plain rows, wrapped to the width: no fence, no highlight"] = function()
  local lines, page = compose({
    md("# Title"),
    { text = "", markdown = false },
    { text = "Use ``` and *.lua here, plainly", markdown = false },
    md("Body."),
  }, { width = 20 })
  eq(lines, { "7|# Title", "0|", "17|Use ``` and *.lua", "13|here, plainly", "5|Body." })
  eq(page.hls, {})
  eq(page.rows, 5)
  eq(page.first, 1)
end

T["lines(): a part not markdown"]["a page's head: its heading and position line as markdown, at the top"] = function()
  local lines, page = compose({
    md("# Handle the tour\n\nGroup 1/2 · Step 1/3 · Core · **focus**: risky"),
    { text = "", markdown = false },
    md("Summary **here**."),
    { text = "", markdown = false },
    md("Body."),
  }, { width = 90 })
  eq(lines, {
    "17|# Handle the tour",
    "0|",
    "42|Group 1/2 · Step 1/3 · Core · **focus**: risky",
    "0|",
    "13|Summary **here**.",
    "0|",
    "5|Body.",
  })
  -- No fenced block: the head is markdown, not fenced.
  eq(blocks(page.lines), {})
  eq(page.hls, {})
  eq(page.first, 1)
end

T["lines(): a fenced block in a block quote: as written, its fence lines hidden as parsed"] = function()
  local lines, page = compose(
    { md({ "> ```sh", "> echo one two three four", "> ```", "> after quote text" }) },
    { width = 12 }
  )
  eq(lines, { "0|> ```sh", "25|> echo one two three four", "0|> ```", "7|> after", "12|> quote text" })
  eq(blocks(page.lines), { "block_quote", "fenced_code_block" })
  eq(hidden_rows(page), fence_rows(page.lines))
  eq(page.rows, 3)
  -- Ended by the quote's end, not closed: no fence added after it.
  local _, open = compose({ md({ "> ```sh", "> x", "after" }) }, { width = 12 })
  eq(open.lines, { "> ```sh", "> x", "after" })
  eq(hidden_rows(open), fence_rows(open.lines))
end

T["lines(): fence lines shown where the highlighting cannot hide them (hide_fences false)"] = function()
  local lines, page = compose({
    md({ "Code:", "```lua", "x = 1", "```", "Flow:", "```mermaid", "graph LR", "```" }, true),
  }, { width = 30, hide_fences = false, results = { { lines = { "+--+" } } } })
  -- Every fence line counts as shown; the diagram's fence is plain (no `mermaid` info string).
  eq(lines, { "5|Code:", "6|```lua", "5|x = 1", "3|```", "5|Flow:", "3|```", "4|+--+", "3|```" })
  eq(page.rows, 8)
  eq(page.blocks, { { first = 6, count = 1 } })
  -- A fence line first: it is the first line shown.
  local _, first = compose({ md({ "```", "x", "```" }) }, { hide_fences = false })
  eq({ first.first, first.rows }, { 1, 3 })
  local _, hidden = compose({ md({ "```", "x", "```" }) }, {})
  eq({ hidden.first, hidden.rows }, { 2, 1 })
end

T["lines(): a table row wider than the width stays one line, its width reported"] = MiniTest.new_set({
  parametrize = {
    {
      "with a leading pipe",
      { "| name | what it is for |", "| --- | --- |", "| `compose` | the lines of the page, never wrapped |" },
      { "25|| name | what it is for |", "13|| --- | --- |", "50|| `compose` | the lines of the page, never wrapped |" },
    },
    {
      "without a leading pipe",
      { "name | what", "--- | ---", "`compose` | the lines of the page, never wrapped" },
      { "11|name | what", "9|--- | ---", "46|`compose` | the lines of the page, never wrapped" },
    },
  },
})

T["lines(): a table row wider than the width stays one line, its width reported"]["%s"] = function(_, text, want)
  local lines, page = compose({ md(text) }, { width = 12 })
  eq(lines, want)
  eq(blocks(page.lines), { "pipe_table" })
  -- Wider than the window: the page cuts it (its → marks).
  eq(require("duet.review.explain.page").cut(page.widths, 12), true)
end

T["lines(): a table ends where another block starts"] = MiniTest.new_set({
  parametrize = {
    {
      "a fence: hidden, the text after it wrapped",
      { "a | b", "--|--", "1 | 2", "```lua", "x = 1", "```", "after text here" },
      { "5|a | b", "5|--|--", "5|1 | 2", "0|```lua", "5|x = 1", "0|```", "10|after text", "4|here" },
      { "pipe_table", "fenced_code_block" },
    },
    {
      "a list item: wrapped",
      { "a | b", "--|--", "- one two three" },
      { "5|a | b", "5|--|--", "9|- one two", "7|  three" },
      { "pipe_table", "list", "list_item" },
    },
    {
      "a heading and a quote: the heading as written, the quote wrapped",
      { "a | b", "--|--", "# Head line here", "> one two three" },
      { "5|a | b", "5|--|--", "16|# Head line here", "9|> one two", "7|> three" },
      { "pipe_table", "block_quote" },
    },
  },
})

T["lines(): a table ends where another block starts"]["%s"] = function(_, text, want, want_blocks)
  local lines, page = compose({ md(text) }, { width = 10 })
  eq(lines, want)
  eq(blocks(page.lines), want_blocks)
end

T["lines(): a fence on a list item's line: read as a fence, the bullet an overlay"] = MiniTest.new_set({
  parametrize = {
    {
      "a diagram on a wide bullet of a list's first item: the fence at 3, not a code block indented",
      { "-   ```mermaid", "flowchart LR", "```", "-   next item" },
      { "0|   ```", "14|    rendering…", "0|   ```", "13|-   next item" },
      { { row = 1, col = 0, text = "-", hl = "@markup.list" } },
      { "fenced_code_block", "list", "list_item" },
    },
    {
      "a diagram on a wide bullet after an item: the fence in that item",
      { "- one", "-   ```mermaid", "flowchart LR", "```" },
      { "5|- one", "0|    ```", "14|    rendering…", "0|    ```" },
      { { row = 2, col = 0, text = "-", hl = "@markup.list" } },
      { "list", "list_item", "fenced_code_block" },
    },
    {
      "an agent's fence on a bullet line: the fence at the item's indent, the list one list",
      { "- a", "- ```sh", "  ls", "  ```", "- b" },
      { "3|- a", "0|  ```sh", "4|  ls", "0|  ```", "3|- b" },
      { { row = 2, col = 0, text = "-", hl = "@markup.list" } },
      { "list", "list_item", "fenced_code_block", "list_item" },
    },
    {
      "an agent's fence on a wide numbered bullet, first: at 3, closed at 3",
      { "10.  ```sh", "     ls", "     ```" },
      { "0|   ```sh", "7|     ls", "0|   ```" },
      { { row = 1, col = 0, text = "10.", hl = "@markup.list" } },
      { "fenced_code_block" },
    },
  },
})

T["lines(): a fence on a list item's line: read as a fence, the bullet an overlay"]["%s"] = function(
  _,
  text,
  want,
  want_overlays,
  want_blocks
)
  local lines, page = compose({ md(text, true) }, { width = 30 })
  eq(lines, want)
  eq(page.overlays, want_overlays)
  eq(blocks(page.lines), want_blocks)
end

T["lines(): a fence on a list item's line, fence lines shown: the bullet as written, no overlay"] = MiniTest.new_set({
  parametrize = {
    {
      "a diagram on a wide bullet of a list's first item: the item goes on",
      { "-   ```mermaid", "flowchart LR", "```", "-   next item" },
      { "7|-   ```", "14|    rendering…", "7|    ```", "13|-   next item" },
      { "list", "list_item", "fenced_code_block", "list_item" },
    },
    {
      "a diagram on a bullet after an item",
      { "- one", "- ```mermaid", "flowchart LR", "```" },
      { "5|- one", "5|- ```", "12|  rendering…", "5|  ```" },
      { "list", "list_item", "list_item", "fenced_code_block" },
    },
    {
      "an agent's fence on a bullet line: as written",
      { "- a", "- ```sh", "  ls", "  ```", "- b" },
      { "3|- a", "7|- ```sh", "4|  ls", "5|  ```", "3|- b" },
      { "list", "list_item", "list_item", "fenced_code_block", "list_item" },
    },
    {
      "an agent's fence on a bullet line left open: closed at the item's content column",
      { "- step", "- ```lua", "  code" },
      { "6|- step", "8|- ```lua", "6|  code", "5|  ```" },
      { "list", "list_item", "list_item", "fenced_code_block" },
    },
  },
})

T["lines(): a fence on a list item's line, fence lines shown: the bullet as written, no overlay"]["%s"] = function(
  _,
  text,
  want,
  want_blocks
)
  local lines, page = compose({ md(text, true) }, { width = 30, hide_fences = false })
  eq(lines, want)
  eq(page.overlays, {})
  eq(blocks(page.lines), want_blocks)
end

T["lines(): widths as Neovim's query conceals: an escape's backslash as it does, a shortcut link's brackets hidden"] = function()
  local width = h.query_hides_escape() and 24 or 25
  eq((compose({ md("use \\*ptr and items[i] here") }, { width = 90 })), { width .. "|use \\*ptr and items[i] here" })
end

T["sources()"] = function()
  local compose_mod = require("duet.review.explain.compose")
  eq(
    compose_mod.sources({
      { text = "```mermaid\nnot one\n```", markdown = true },
      FLOW,
      md({ "  ```mermaid", "  graph TD", "  ```", "```lua", "```mermaid", "```" }, true),
    }),
    { "graph LR\nA-->B", "graph TD" }
  )
end

-- Markdown off ------------------------------------------------------------------------------------

T["lines() with markdown off"] = MiniTest.new_set()

T["lines() with markdown off"]["as written: no fence added, raw widths, diagrams drawn"] = function()
  local lines, page = compose({
    { text = "Nums", markdown = false },
    { text = "", markdown = false },
    md({ "A **b** and [c](u) go", "- ```mermaid", "  graph", "  ```", "```lua", "x" }, true),
  }, { width = 16, markdown = false, results = { { lines = { "+--+", "|AB|" } } } })
  eq(lines, {
    "4|Nums",
    "0|",
    "11|A **b** and",
    "9|[c](u) go",
    "6|- +--+",
    "6|  |AB|",
    "6|```lua",
    "1|x",
  })
  eq(page.hls, {})
  eq(page.blocks, { { first = 4, count = 2 } })
  eq(page.rows, 8)
end

return T
