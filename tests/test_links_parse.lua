local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- parse() ----------------------------------------------------------------------

---@param path string
---@param s integer
---@param e integer
---@param extra? table line, end_line, col
---@return table
local function link(path, s, e, extra)
  return vim.tbl_extend("force", { path = path, s = s, e = e }, extra or {})
end

-- Lines as Claude Code and the tools it runs print them.
T["parse()"] = MiniTest.new_set({
  parametrize = {
    { "path:line", "see lua/duet/init.lua:10 now", { link("lua/duet/init.lua", 5, 24, { line = 10 }) } },
    { "path:line:col", "lua/duet/init.lua:10:5", { link("lua/duet/init.lua", 1, 22, { line = 10, col = 5 }) } },
    { "path:line-line", "init.lua:10-20", { link("init.lua", 1, 14, { line = 10, end_line = 20 }) } },
    { "path:Lline-Lline", "a.lua:L10-L20", { link("a.lua", 1, 13, { line = 10, end_line = 20 }) } },
    { "path:Lline", "a.lua:L7", { link("a.lua", 1, 8, { line = 7 }) } },
    { "path#Lline", "a.lua#L10", { link("a.lua", 1, 9, { line = 10 }) } },
    { "path#Lline-Lline", "a.lua#L10-L20", { link("a.lua", 1, 13, { line = 10, end_line = 20 }) } },
    { "path#Lline-line", "a.lua#L10-20", { link("a.lua", 1, 12, { line = 10, end_line = 20 }) } },
    { "path#LlineCcol", "a.lua#L10C5", { link("a.lua", 1, 11, { line = 10, col = 5 }) } },
    { "@path", "look at @lua/duet/init.lua", { link("lua/duet/init.lua", 9, 26) } },
    {
      "@path (lines a-b), as duet sends it",
      "@lua/duet/init.lua (lines 10-20)",
      { link("lua/duet/init.lua", 1, 32, { line = 10, end_line = 20 }) },
    },
    { "@path (line n)", "@lua/x.lua (line 4) next", { link("lua/x.lua", 1, 19, { line = 4 }) } },
    { "in backticks", "use `lua/duet/init.lua:42` here", { link("lua/duet/init.lua", 6, 25, { line = 42 }) } },
    { "bare name in backticks", "edit `Makefile` first", { link("Makefile", 7, 14) } },
    { "bare name with a line", "Makefile:12", { link("Makefile", 1, 11, { line = 12 }) } },
    { "tool call header", "⏺ Read(lua/duet/init.lua)", { link("lua/duet/init.lua", 10, 26) } },
    { "tool result", "  ⎿  Wrote 120 lines to tests/test_links.lua", { link("tests/test_links.lua", 27, 46) } },
    { "box drawing around", "│ a.lua:3 │", { link("a.lua", 5, 11, { line = 3 }) } },
    {
      "two links on a line",
      "a.lua:3 and b/c.lua:4",
      { link("a.lua", 1, 7, { line = 3 }), link("b/c.lua", 13, 21, { line = 4 }) },
    },
    { "go compiler error", "./foo.go:12:3: undefined: x", { link("./foo.go", 1, 13, { line = 12, col = 3 }) } },
    { "lua error", "lua/duet/x.lua:10: attempt to index nil", { link("lua/duet/x.lua", 1, 17, { line = 10 }) } },
    { "rust error", "  --> src/main.rs:10:5", { link("src/main.rs", 7, 22, { line = 10, col = 5 }) } },
    { "js stack frame", "    at f (/abs/a.js:10:5)", { link("/abs/a.js", 11, 24, { line = 10, col = 5 }) } },
    { "python traceback", '  File "x.py", line 10, in f', { link("x.py", 9, 22, { line = 10 }) } },
    { "absolute path", "/Users/me/p/a.lua:3", { link("/Users/me/p/a.lua", 1, 19, { line = 3 }) } },
    { "home path", "~/notes.md", { link("~/notes.md", 1, 10) } },
    { "parent path", "../a.lua:3", { link("../a.lua", 1, 10, { line = 3 }) } },
    { "diff stat", " lua/duet/links.lua | 30 +++", { link("lua/duet/links.lua", 2, 19) } },
    { "markdown bold", "**lua/a.lua**", { link("lua/a.lua", 3, 11) } },
    { "@ before markdown bold", "@**a.lua**", { link("a.lua", 1, 8) } },
    { "@ inside markdown bold", "**@a.lua**", { link("a.lua", 3, 8) } },
    { "markdown link", "[x](lua/a.lua#L3)", { link("lua/a.lua", 5, 16, { line = 3 }) } },
    { "trailing punctuation", "(see a.lua:3).", { link("a.lua", 6, 12, { line = 3 }) } },
    { "trailing comma and colon", "a.lua:3, b.lua:", { link("a.lua", 1, 7, { line = 3 }), link("b.lua", 10, 14) } },
    { "leading underscores", "__init__.py", { link("__init__.py", 1, 11) } },
    { "file URI", "file:///abs/a%20b.lua#L3", { link("/abs/a b.lua", 1, 24, { line = 3 }) } },
    { "reversed range", "a.lua:20-10", { link("a.lua", 1, 11, { line = 10, end_line = 20 }) } },
    { "multibyte before", "é → a.lua:3", { link("a.lua", 8, 14, { line = 3 }) } },
    { "https URL", "https://github.com/x/y/blob/main/a.lua#L10", {} },
    { "time and plain words", "at 10:30 and/or not", { link("and/or", 10, 15) } },
    { "number", "42", {} },
    { "empty", "", {} },
    { "rg -n match", "lua/duet/init.lua:12:local M = {}", { link("lua/duet/init.lua", 1, 20, { line = 12 }) } },
    { "rg --column match", "a.lua:12:5:local x", { link("a.lua", 1, 10, { line = 12, col = 5 }) } },
    { "grep match with a URL", "a.lua:3:see http://x", { link("a.lua", 1, 7, { line = 3 }) } },
    { "a clock time", "10:30:00", {} },
    { "URL with a port", "http://host:8080/x", {} },
    { "reversed phrase range", "@a.lua (lines 20-10)", { link("a.lua", 1, 20, { line = 10, end_line = 20 }) } },
    { "file URI with an encoded #", "file:///r/a%23L2", { link("/r/a#L2", 1, 16) } },
    { "file URI with an encoded # and a line", "file:///r/a%23b.lua#L3", { link("/r/a#b.lua", 1, 22, { line = 3 }) } },
  },
})

T["parse()"]["finds %s"] = function(_, line, want)
  eq(require("duet.links").parse(line), want)
end

-- Files that exist, for parse()'s `exists` and find()'s `resolve`.
local FILES = {
  ["a.lua"] = true,
  ["lua/a.lua"] = true,
  ["my-file.lua"] = true,
  ["my-file-12-notes.md"] = true,
  ["2024-01-05-notes.md"] = true,
  ["Makefile"] = true,
  ["lua/duet/some/long/path.lua"] = true,
}

-- Directories that exist.
local DIRS = { ["docs/adr"] = true }

local function exists(path)
  return FILES[path] == true
end

T["parse() with exists"] = MiniTest.new_set({
  parametrize = {
    { "rg -C context line", "lua/a.lua-12-local M = {}", { link("lua/a.lua", 1, 12, { line = 12 }) } },
    { "empty context line", "a.lua-7-", { link("a.lua", 1, 7, { line = 7 }) } },
    { "hyphenated name in a context line", "my-file.lua-3-x", { link("my-file.lua", 1, 13, { line = 3 }) } },
    { "dated name in a context line", "2024-01-05-notes.md-3-x", { link("2024-01-05-notes.md", 1, 21, { line = 3 }) } },
    { "hyphenated name that exists", "see my-file-12-notes.md", { link("my-file-12-notes.md", 5, 23) } },
    { "hyphenated name that does not", "see my-file-12-notes.md.bak", { link("my-file-12-notes.md.bak", 5, 27) } },
    { "hyphen form of a missing file", "docs/x-1-y.md", { link("docs/x-1-y.md", 1, 13) } },
    -- Without an extension or a `/`, the part before the number is too likely a word.
    { "bare name in a context line", "Makefile-3-all:", {} },
    { "bare name in backticks", "`Makefile-3-all`", { link("Makefile-3-all", 2, 15) } },
    { "match lines come first", "a.lua:3:x-1-y", { link("a.lua", 1, 7, { line = 3 }) } },
    { "context line with colons in its text", "a.lua-4-x:5:y", { link("a.lua", 1, 7, { line = 4 }) } },
  },
})

T["parse() with exists"]["finds %s"] = function(_, line, want)
  eq(require("duet.links").parse(line, { exists = exists }), want)
end

T["parse() without exists"] = function()
  -- Nothing to check the path against: the whole token is the name.
  eq(require("duet.links").parse("lua/a.lua-12-local"), { link("lua/a.lua-12-local", 1, 18) })
end

-- find() -------------------------------------------------------------------------

---@param path string
---@param row integer
---@param s integer
---@param e integer
---@param extra? table line, end_line, col, tail
---@return table
local function found(path, row, s, e, extra)
  return vim.tbl_extend("force", link(path, s, e, extra), { row = row, abs = "/r/" .. path })
end

local LONG = "lua/duet/some/long/path.lua"

T["find()"] = MiniTest.new_set({
  parametrize = {
    {
      "a reference wrapped by the terminal",
      { "xxxx lua/duet/so", "me/long/path.lua:120 after" },
      16,
      { found(LONG, 1, 6, 16, { line = 120, tail = { row = 2, s = 1, e = 20 } }) },
    },
    {
      "a reference wrapped and indented by a TUI",
      { "⏺ x lua/duet/some/long", "  /path.lua:12 y" },
      22,
      { found(LONG, 1, 7, 24, { line = 12, tail = { row = 2, s = 3, e = 14 } }) },
    },
    {
      "a line number split by the wrap",
      { "see lua/a.lua:1", "20 now" },
      15,
      { found("lua/a.lua", 1, 5, 15, { line = 120, tail = { row = 2, s = 1, e = 2 } }) },
    },
    {
      "a row a cell short of the width",
      { "xxxx lua/duet/so", "  me/long/path.lua" },
      17,
      { found(LONG, 1, 6, 16, { tail = { row = 2, s = 3, e = 18 } }) },
    },
    {
      "a row that is not full",
      { "xxxx lua/duet/so", "me/long/path.lua:120" },
      30,
      {},
    },
    {
      "halves that do not join into a file",
      { "aaaa a.lua:3", "a.lua" },
      12,
      { found("a.lua", 1, 6, 12, { line = 3 }), found("a.lua", 2, 1, 5) },
    },
    { "no width", { "xxxx lua/duet/so", "me/long/path.lua:120" }, false, {} },
    {
      "a row wider than the terminal, from before it was narrowed",
      { "xxxx lua/duet/so", "me/long/path.lua:120" },
      12,
      {},
    },
    {
      "a terminal wrap at a space after a reference",
      { "see lua/a.lua:1", " 2 tests" },
      15,
      { found("lua/a.lua", 1, 5, 15, { line = 1 }) },
    },
    {
      "a TUI wrap at a space after a reference",
      { "  see lua/a.lua:1", "  2 tests" },
      17,
      { found("lua/a.lua", 1, 7, 17, { line = 1 }) },
    },
    {
      "a row a cell short that ends with a link",
      { "see lua/a.lua:1", "2. next" },
      16,
      { found("lua/a.lua", 1, 5, 15, { line = 1 }) },
    },
    {
      "a terminal wrap in a row a cell short",
      { "xxxx lua/duet/so", "me/long/path.lua" },
      18,
      {},
    },
    { "a context line naming a directory", { "docs/adr-0001-use-x.md" }, false, {} },
    {
      "a space the terminal wrapped onto the next row",
      { LONG .. ":1", " 2 tests" },
      29,
      { found(LONG, 1, 1, 29, { line = 1 }) },
    },
    {
      "a TUI's rows padded with spaces",
      { "  x lua/duet/some/lon ", "  g/path.lua:3 y      " },
      22,
      { found(LONG, 1, 5, 21, { line = 3, tail = { row = 2, s = 3, e = 14 } }) },
    },
    {
      "a reference over three rows",
      { "aaaa lua/duet/so", "me/long/path.lua", ":5 b" },
      16,
      {},
    },
    {
      "a wrapped context line",
      { "lua/duet/some/long/pa", "th.lua-9-text" },
      21,
      { found(LONG, 1, 1, 21, { line = 9, tail = { row = 2, s = 1, e = 8 } }) },
    },
    {
      "links on the rows around a wrapped one",
      { "a.lua:1 lua/duet/some", "/long/path.lua:2 a.lua:3" },
      21,
      {
        found("a.lua", 1, 1, 7, { line = 1 }),
        found(LONG, 1, 9, 21, { line = 2, tail = { row = 2, s = 1, e = 16 } }),
        found("a.lua", 2, 18, 24, { line = 3 }),
      },
    },
  },
})

T["find()"]["finds %s"] = function(_, lines, width, want)
  local got = require("duet.links").find(lines, {
    width = width or nil,
    resolve = function(path)
      return (exists(path) or DIRS[path]) and ("/r/" .. path) or nil
    end,
    is_file = function(abs)
      return exists(abs:sub(4))
    end,
  })
  eq(got, want)
end

T["find()"]["starts at the given row"] = function()
  local got = require("duet.links").find({ "a.lua:2" }, {
    first = 7,
    resolve = function(path)
      return "/r/" .. path
    end,
  })
  eq(got, { found("a.lua", 7, 1, 7, { line = 2 }) })
end

-- parse_ref() --------------------------------------------------------------------

T["parse_ref()"] = MiniTest.new_set({
  parametrize = {
    { "a path", "a.lua:3", false, { path = "a.lua", line = 3 } },
    { "a relative OSC 8 target", "lua/a.lua#L5", false, { path = "lua/a.lua", line = 5 } },
    { "a bare name when marked", "README", true, { path = "README" } },
    { "a bare name unmarked", "README", false, nil },
    { "a URL", "https://example.com/a.lua", true, nil },
    { "a file URI with a host", "file://localhost/a.lua", false, { path = "/a.lua" } },
  },
})

T["parse_ref()"]["parses %s"] = function(_, token, marked, want)
  eq(require("duet.links").parse_ref(token, marked), want)
end

-- cell_to_byte() -----------------------------------------------------------------

T["cell_to_byte()"] = MiniTest.new_set({
  parametrize = {
    { "ASCII", "ab cd", 3, 3 },
    { "cell 0", "⏺ x", 0, 0 },
    { "after a one-cell symbol", "⏺ link", 2, 4 },
    { "after wide characters", "漢字 link", 5, 7 },
    { "past the end", "ab", 10, 2 },
    { "empty line", "", 4, 0 },
  },
})

T["cell_to_byte()"]["converts %s"] = function(_, text, cell, want)
  eq(require("duet.links").cell_to_byte(text, cell), want)
end

-- resolve() ----------------------------------------------------------------------

T["click_keys()"] = MiniTest.new_set({
  parametrize = {
    { "<C-LeftMouse>", { drag = "<C-LeftDrag>", release = "<C-LeftRelease>", button = "Left", count = "" } },
    { "<c-leftmouse>", { drag = "<C-LeftDrag>", release = "<C-LeftRelease>", button = "Left", count = "" } },
    { "<C-M-LeftMouse>", { drag = "<C-M-LeftDrag>", release = "<C-M-LeftRelease>", button = "Left", count = "" } },
    { "<A-RightMouse>", { drag = "<M-RightDrag>", release = "<M-RightRelease>", button = "Right", count = "" } },
    -- A double click's drag and release carry its count.
    { "<2-C-LeftMouse>", { drag = "<2-C-LeftDrag>", release = "<2-C-LeftRelease>", button = "Left", count = "2-" } },
    { "<MiddleMouse>", { drag = "<MiddleDrag>", release = "<MiddleRelease>", button = "Middle", count = "" } },
    { "gf", nil },
    { "<C-LeftRelease>", nil },
    -- Two keys, the last a press.
    { "<Space><LeftMouse>", nil },
  },
})

T["click_keys()"]["for %s"] = function(lhs, want)
  -- Compared as keys: `<M-C-LeftDrag>` is `<C-M-LeftDrag>`.
  local function codes(keys)
    return keys
      and {
        drag = vim.keycode(keys.drag),
        release = vim.keycode(keys.release),
        button = keys.button,
        count = keys.count,
      }
  end
  eq(codes(require("duet.links").click_keys(lhs)), codes(want))
end

T["counted_clicks()"] = MiniTest.new_set({
  parametrize = {
    { "<C-LeftMouse>", { "<2-C-LeftMouse>", "<3-C-LeftMouse>", "<4-C-LeftMouse>" } },
    { "<c-leftmouse>", { "<2-C-LeftMouse>", "<3-C-LeftMouse>", "<4-C-LeftMouse>" } },
    { "<C-M-LeftMouse>", { "<2-C-M-LeftMouse>", "<3-C-M-LeftMouse>", "<4-C-M-LeftMouse>" } },
    { "<RightMouse>", { "<2-RightMouse>", "<3-RightMouse>", "<4-RightMouse>" } },
    -- A key that has a count already is one of them.
    { "<2-C-LeftMouse>", {} },
    { "<C-LeftRelease>", {} },
    { "gf", {} },
    { "<Space><LeftMouse>", {} },
  },
})

T["counted_clicks()"]["for %s"] = function(lhs, want)
  -- Compared as keys: `<2-C-LeftMouse>` is `<C-2-LeftMouse>`.
  eq(vim.tbl_map(vim.keycode, require("duet.links").counted_clicks(lhs)), vim.tbl_map(vim.keycode, want))
end

T["resolve()"] = MiniTest.new_set()

local function repo()
  return h.tmp_git_repo({ ["lua/a.lua"] = "a\n", ["top.lua"] = "top\n", ["dir/x.txt"] = "x\n" })
end

T["resolve()"]["finds a path relative to cwd"] = function()
  local root = repo()
  eq(require("duet.links").resolve("lua/a.lua", root), root .. "/lua/a.lua")
end

T["resolve()"]["falls back to the git root"] = function()
  local root = repo()
  eq(require("duet.links").resolve("top.lua", root .. "/lua"), root .. "/top.lua")
end

T["resolve()"]["prefers cwd over the git root"] = function()
  local root = h.tmp_git_repo({ ["a.lua"] = "root\n", ["sub/a.lua"] = "sub\n" })
  eq(require("duet.links").resolve("a.lua", root .. "/sub"), root .. "/sub/a.lua")
end

T["resolve()"]["takes absolute paths as they are"] = function()
  local root = repo()
  eq(require("duet.links").resolve(root .. "/top.lua", "/"), root .. "/top.lua")
end

T["resolve()"]["normalizes ./ and .."] = function()
  local root = repo()
  eq(require("duet.links").resolve("./lua/../top.lua", root), root .. "/top.lua")
end

T["resolve()"]["expands ~"] = function()
  local home = h.tmp_dir()
  vim.fn.writefile({ "x" }, home .. "/notes.md")
  local saved = vim.env.HOME
  vim.env.HOME = home
  local abs = require("duet.links").resolve("~/notes.md", "/")
  vim.env.HOME = saved
  eq(abs, home .. "/notes.md")
end

T["resolve()"]["finds directories"] = function()
  local root = repo()
  eq(require("duet.links").resolve("dir", root), root .. "/dir")
end

T["resolve()"]["resolver() resolves many paths from one cwd"] = function()
  local root = repo()
  local resolve = require("duet.links").resolver(root .. "/lua")
  eq({ resolve("a.lua"), resolve("top.lua"), (resolve("nope.lua")) }, { root .. "/lua/a.lua", root .. "/top.lua" })
end

T["resolve()"]["reports a missing file"] = function()
  local root = repo()
  local abs, err = require("duet.links").resolve("nope.lua", root)
  eq(abs, nil)
  eq(err, "links: no such file 'nope.lua'")
end

T["resolve()"]["keeps $NAME as it is while NAME is set (#189)"] = function()
  local root = h.tmp_git_repo({ ["$DUET_T189.lua"] = "literal\n", ["top.lua"] = "top\n" })
  local saved = vim.env.DUET_T189
  vim.env.DUET_T189 = "top"
  local got = {
    require("duet.links").resolve("$DUET_T189.lua", root),
    require("duet.links").resolve(root .. "/$DUET_T189.lua", "/"),
  }
  vim.env.DUET_T189 = saved
  eq(got, { root .. "/$DUET_T189.lua", root .. "/$DUET_T189.lua" })
end

return T
