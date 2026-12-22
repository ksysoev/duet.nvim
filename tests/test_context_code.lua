-- Unit tests of the code providers ({function}, {class}, {diff}, {visible}) and of
-- context.motion_range(), on fixture buffers in this process.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local root

---A buffer for `root/<name>` with `lines` and filetype `ft`, shown in the current window.
---@param name string
---@param lines string[]
---@param ft? string
---@return integer buf
local function fixture(name, lines, ft)
  local path = vim.fs.joinpath(root, name)
  vim.cmd("enew!")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_name(buf, path)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = ft or ""
  vim.bo[buf].modified = false
  return buf
end

---A context for `buf` in the current window, with `extra` over it.
---@param buf integer
---@param extra? table
---@return duet.Context
local function ctx_for(buf, extra)
  return vim.tbl_extend("force", {
    buf = buf,
    win = vim.api.nvim_get_current_win(),
    cursor = { 1, 0 },
    cwd = root,
  }, extra or {})
end

---Every value context.get() returns, in a list.
---@param name string
---@param ctx duet.Context
---@return table
local function get(name, ctx)
  return { require("duet.context").get(name, ctx) }
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
      root = h.tmp_dir()
      vim.cmd("silent! %bwipeout!")
    end,
    post_case = function()
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

-- {function} and {class} ---------------------------------------------------------------

-- A function on lines 3-7 with a blank line (5) in its body, and one nested in it (9-11).
local LUA = {
  "local M = {}",
  "",
  "function M.run(x)",
  "  local y = x + 1",
  "",
  "  return y",
  "end",
  "",
  "local function outer()",
  "  local inner = function() return 1 end",
  "end",
}

T["{function}"] = MiniTest.new_set({
  parametrize = {
    { "on the first line", { 3, 0 }, 3, 7, "function_declaration", "M.run" },
    { "on its last line", { 7, 2 }, 3, 7, "function_declaration", "M.run" },
    { "on a blank line in the body", { 5, 0 }, 3, 7, "function_declaration", "M.run" },
    { "on leading whitespace", { 4, 0 }, 3, 7, "function_declaration", "M.run" },
    { "past the end of the line", { 4, 40 }, 3, 7, "function_declaration", "M.run" },
    { "in a nested one, the innermost", { 10, 30 }, 10, 10, "function_definition", vim.NIL },
    { "in the outer one, outside the nested", { 10, 2 }, 9, 11, "function_declaration", "outer" },
  },
})

T["{function}"]["at the cursor %s"] = function(_, cursor, first, last, type, name)
  local buf = fixture("a.lua", LUA, "lua")
  local result = get("function", ctx_for(buf, { cursor = cursor }))[1]
  eq(result.text, require("duet.context").location("a.lua", { first, last }))
  eq(vim.json.decode(vim.json.encode(result.data)), result.data)
  eq(result.data, {
    path = "a.lua",
    start_line = first,
    end_line = last,
    type = type,
    name = name ~= vim.NIL and name or nil,
  })
end

T["{function} is empty, and says why"] = MiniTest.new_set({
  parametrize = {
    { "outside any function", "a.lua", LUA, "lua", { 2, 0 }, "no function at the cursor" },
    { "on a line before it", "a.lua", LUA, "lua", { 1, 5 }, "no function at the cursor" },
    { "without a parser", "a.txt", { "x" }, "text", { 1, 0 }, "no Treesitter parser for text" },
    { "without a filetype", "a", { "x" }, "", { 1, 0 }, "no Treesitter parser for this buffer" },
  },
})

T["{function} is empty, and says why"]["%s"] = function(_, name, lines, ft, cursor, why)
  local buf = fixture(name, lines, ft)
  eq(get("function", ctx_for(buf, { cursor = cursor })), { nil, nil, why })
end

T["{function} is empty for a buffer that is not a file"] = function()
  vim.cmd("enew!")
  vim.bo.filetype = "lua"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, LUA)
  eq(get("function", ctx_for(vim.api.nvim_get_current_buf(), { cursor = { 4, 0 } })), {})
end

T["{function} reads the buffer as it is now"] = function()
  local buf = fixture("a.lua", { "local x = 1" }, "lua")
  local ctx = ctx_for(buf, { cursor = { 2, 0 } })
  eq(get("function", ctx)[3], "no function at the cursor")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local function f()", "  return 1", "end" })
  eq(get("function", ctx)[1].text, "a.lua:L1-L3")
end

T["{function} ends on the line before a node that ends at column 0"] = function()
  -- A C macro's node takes its newline: it ends at column 0 of the next line.
  local buf = fixture("a.c", { "#define SQ(x) ((x) * (x))", "int y;" }, "c")
  local parser = assert(vim.treesitter.get_parser(buf, "c"))
  local node = assert(parser:parse()[1]:root():named_child(0))
  local start_row, _, end_row, end_col = node:range()
  eq({ node:type(), start_row, end_row, end_col }, { "preproc_function_def", 0, 1, 0 })
  require("duet.context.providers.treesitter").FUNCTION_TYPES.preproc_function_def = true
  eq(get("function", ctx_for(buf, { cursor = { 1, 3 } }))[1].text, "a.c:L1")
end

T["{class}"] = MiniTest.new_set()

T["{class}"]["a C struct at the cursor"] = function()
  local buf = fixture("a.c", { "int z;", "struct point {", "  int x;", "", "  int y;", "};" }, "c")
  local result = get("class", ctx_for(buf, { cursor = { 4, 0 } }))[1]
  eq(vim.json.decode(vim.json.encode(result.data)), result.data)
  eq(result, {
    text = "a.c:L2-L6",
    data = { path = "a.c", start_line = 2, end_line = 6, type = "struct_specifier", name = "point" },
  })
end

T["{class}"]["never the tree's root, which may share a class's type (Python's module)"] = function()
  local types = require("duet.context.providers.treesitter").CLASS_TYPES
  -- C's root, made a class type here as Python's `module` is one.
  types.translation_unit = true
  local buf = fixture("a.c", { "int z;", "struct point {", "  int x;", "};" }, "c")
  eq(get("class", ctx_for(buf, { cursor = { 1, 0 } })), { nil, nil, "no class at the cursor" })
  eq(get("class", ctx_for(buf, { cursor = { 3, 0 } }))[1].text, "a.c:L2-L4")
end

T["{class}"]["a use of a C struct is not the struct"] = function()
  local buf = fixture(
    "a.c",
    { "struct point { int x; };", "struct point;", "int f(void) {", "  struct point *p = 0;", "  return 0;", "}" },
    "c"
  )
  eq(get("class", ctx_for(buf, { cursor = { 4, 4 } })), { nil, nil, "no class at the cursor" })
  eq(get("class", ctx_for(buf, { cursor = { 2, 0 } })), { nil, nil, "no class at the cursor" })
  eq(get("class", ctx_for(buf, { cursor = { 1, 16 } }))[1].text, "a.c:L1")
end

T["{function} in code injected in another language (a Markdown code block)"] = function()
  local buf =
    fixture("a.md", { "# Title", "", "```lua", "local function foo()", "  return 1", "end", "```" }, "markdown")
  local result = get("function", ctx_for(buf, { cursor = { 5, 2 } }))[1]
  eq(result.text, "a.md:L4-L6")
end

T["{class}"]["is empty in Lua, and says why"] = function()
  local buf = fixture("a.lua", LUA, "lua")
  eq(get("class", ctx_for(buf, { cursor = { 4, 0 } })), { nil, nil, "no class at the cursor" })
end

-- {diff} --------------------------------------------------------------------------------

---A repository at `root` with a.lua (`one`, `two`) committed.
local function repo()
  h.git_repo({ { files = { ["a.lua"] = { "one", "two" } }, message = "initial" } }, { root = root })
end

T["{diff}"] = MiniTest.new_set()

T["{diff}"]["of a changed file: its git diff HEAD, fenced"] = function()
  repo()
  h.write_file(root, "a.lua", { "one", "TWO" })
  -- Staged changes count too.
  h.git(root, "add", "a.lua")
  local buf = fixture("a.lua", { "one", "TWO" }, "lua")
  local want = vim.trim(h.git(root, "diff", "HEAD", "--", "a.lua"))
  eq(want:find("+TWO", 1, true) ~= nil, true)
  local result = get("diff", ctx_for(buf))[1]
  eq(vim.json.decode(vim.json.encode(result.data)), result.data)
  eq(result, { text = "```diff\n" .. want .. "\n```", block = true, data = { path = "a.lua", diff = want } })
end

T["{diff}"]["takes the path literally: [ ] * ? in it match no other file"] = function()
  h.git_repo({
    { files = { ["[a].lua"] = { "one" }, ["a.lua"] = { "one" } }, message = "initial" },
  }, { root = root })
  h.write_file(root, "[a].lua", { "BRACKETS" })
  h.write_file(root, "a.lua", { "PLAIN" })
  local buf = fixture("[a].lua", { "BRACKETS" }, "lua")
  local text = get("diff", ctx_for(buf))[1].text
  eq(text:find("+BRACKETS", 1, true) ~= nil, true)
  eq(text:find("PLAIN", 1, true), nil)
end

T["{diff}"]["a longer fence around backticks"] = function()
  repo()
  h.write_file(root, "a.lua", { "one", "```" })
  local buf = fixture("a.lua", { "one", "```" }, "lua")
  eq(vim.startswith(get("diff", ctx_for(buf))[1].text, "````diff\n"), true)
end

T["{diff}"]["is empty, and says why"] = MiniTest.new_set({
  parametrize = {
    { "unchanged", true, "a.lua", "^no changes to a%.lua since HEAD$" },
    { "untracked", true, "new.lua", "^no changes to new%.lua since HEAD$" },
    { "not in a repository", false, "a.lua", "^git diff failed: fatal: not a git repository" },
  },
})

T["{diff}"]["is empty, and says why"]["%s"] = function(_, in_repo, name, why)
  if in_repo then
    repo()
  end
  h.write_file(root, name, { "one", "two" })
  local buf = fixture(name, { "one", "two" }, "lua")
  local got = get("diff", ctx_for(buf))
  eq({ got[1], got[2] }, {})
  eq(got[3]:match(why) ~= nil, true)
end

T["{diff}"]["without HEAD, says why"] = function()
  h.git_repo({ { files = { ["a.lua"] = { "one" } } } }, { root = root })
  local buf = fixture("a.lua", { "one" }, "lua")
  eq(get("diff", ctx_for(buf))[3]:match("^git diff failed: fatal: ") ~= nil, true)
end

T["{diff}"]["without git, says why"] = function()
  repo()
  local buf = fixture("a.lua", { "one", "two" }, "lua")
  local path = vim.env.PATH
  vim.env.PATH = h.tmp_dir()
  local ok, got = pcall(get, "diff", ctx_for(buf))
  vim.env.PATH = path
  eq(ok, true)
  eq(got, { nil, nil, "git is not available" })
end

T["{diff}"]["a git that does not answer in time is killed, and says why"] = function()
  repo()
  local buf = fixture("a.lua", { "one", "two" }, "lua")
  local slow = h.slow_git(h.tmp_dir(), "diff-index")
  require("duet.context.providers.diff").TIMEOUT_MS = 200
  local path = vim.env.PATH
  vim.env.PATH = slow.bin .. ":" .. path
  local start = vim.uv.hrtime()
  local ok, got = pcall(get, "diff", ctx_for(buf))
  local took_ms = (vim.uv.hrtime() - start) / 1e6
  vim.env.PATH = path
  -- Its child holds git's output open: {diff} gives up at its deadline anyway, not twice it.
  local gone = slow:hung() and h.wait(function()
    return slow:gone()
  end, 2000)
  slow:kill()
  eq(ok, true)
  eq(got, { nil, nil, "git diff took longer than 200 ms" })
  eq(took_ms < 400, true)
  eq(gone, true)
end

T["{diff}"]["stops the child of a git that has exited, which holds its output"] = function()
  repo()
  local buf = fixture("a.lua", { "one", "two" }, "lua")
  local bin = h.tmp_dir()
  local child = bin .. "/child"
  -- Exits at once, its child holding the output; run once (--version) as h.slow_git does.
  h.write_file(bin, "git", {
    "#!/bin/sh",
    '[ "$1" = --version ] && exit 0',
    ('sleep 60 & echo $! > "%s.tmp" && mv "%s.tmp" "%s"'):format(child, child, child),
    "exit 0",
  })
  assert(vim.uv.fs_chmod(bin .. "/git", tonumber("755", 8)))
  h.run({ bin .. "/git", "--version" })
  require("duet.context.providers.diff").TIMEOUT_MS = 200
  local path = vim.env.PATH
  vim.env.PATH = bin .. ":" .. path
  local got = get("diff", ctx_for(buf))
  vim.env.PATH = path
  local pid = vim.uv.fs_stat(child) and tonumber(vim.fn.readfile(child)[1])
  local gone = pid ~= nil and h.wait(function()
    return vim.uv.kill(pid, 0) ~= 0
  end, 2000)
  if pid then
    vim.uv.kill(pid, "sigkill")
  end
  eq(got, { nil, nil, "git diff took longer than 200 ms" })
  eq(gone, true)
end

T["{diff}"]["where it cannot wait, says why and stops git"] = function()
  repo()
  local buf = fixture("a.lua", { "one", "two" }, "lua")
  local slow = h.slow_git(h.tmp_dir(), "diff-index")
  local path, wait = vim.env.PATH, vim.wait
  vim.env.PATH = slow.bin .. ":" .. path
  -- What vim.wait() does in a fast callback, once git and its child run.
  -- selene: allow(incorrect_standard_library_use)
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.wait = function()
    wait(h.timeout(2000), function()
      return slow:hung()
    end, 10)
    error("E5560: vim.wait must not be called in a fast event context", 0)
  end
  local ok, got = pcall(get, "diff", ctx_for(buf))
  -- selene: allow(incorrect_standard_library_use)
  vim.wait = wait
  vim.env.PATH = path
  local gone = slow:hung() and h.wait(function()
    return slow:gone()
  end, 2000)
  slow:kill()
  eq(ok, true)
  eq(got, { nil, nil, "git diff cannot wait: E5560: vim.wait must not be called in a fast event context" })
  eq(gone, true)
end

T["{diff}"]["is empty for a buffer that is not a file"] = function()
  vim.cmd("enew!")
  eq(get("diff", ctx_for(vim.api.nvim_get_current_buf())), {})
end

-- {visible} -----------------------------------------------------------------------------

---`n` lines `line 1` … `line <n>`.
---@param n integer
---@return string[]
local function numbered(n)
  return vim.tbl_map(function(i)
    return "line " .. i
  end, vim.fn.range(1, n))
end

T["{visible}"] = MiniTest.new_set()

T["{visible}"]["the window's lines, as {selection} renders them"] = function()
  local buf = fixture("a.lua", numbered(200), "lua")
  vim.cmd("normal! 50Gzt")
  local first, last = vim.fn.line("w0"), vim.fn.line("w$")
  eq({ first, last > first, last < 200 }, { 50, true, true })
  local ctx = ctx_for(buf)
  local range = { start_line = first, end_line = last, mode = "line" }
  local want = get("selection", vim.tbl_extend("force", ctx, { range = range }))
  eq(get("visible", ctx), want)
  eq(want[1].data.start_line, 50)
end

T["{visible}"]["is empty for a window gone, or showing another buffer"] = function()
  local buf = fixture("a.lua", numbered(5), "lua")
  local other = vim.api.nvim_create_buf(false, true)
  eq(get("visible", ctx_for(other)), {})
  eq(get("visible", ctx_for(buf, { win = 99999 })), {})
end

-- motion_range() ------------------------------------------------------------------------

T["motion_range()"] = MiniTest.new_set({
  parametrize = {
    { "line", "line", { 2, 3 }, { 3, 4 }, { start_line = 2, end_line = 3, mode = "line" } },
    {
      "char",
      "char",
      { 1, 6 },
      { 2, 2 },
      { start_line = 1, end_line = 2, mode = "char", start_col = 7, end_col = 3 },
    },
    {
      "char past the end of the line",
      "char",
      { 3, 0 },
      { 3, 99 },
      { start_line = 3, end_line = 3, mode = "char", start_col = 1, end_col = 5 },
    },
    {
      "block",
      "block",
      { 1, 4 },
      { 2, 1 },
      { start_line = 1, end_line = 2, mode = "block", start_col = 5, end_col = 2 },
    },
    { "an unknown kind", "word", { 1, 0 }, { 2, 0 }, vim.NIL },
  },
})

T["motion_range()"]["%s"] = function(_, kind, first, last, want)
  local buf = fixture("a.lua", { "local abc = 1", "return abc", "x = 1" }, "lua")
  vim.api.nvim_buf_set_mark(buf, "[", first[1], first[2], {})
  vim.api.nvim_buf_set_mark(buf, "]", last[1], last[2], {})
  eq(require("duet.context").motion_range(buf, kind), want ~= vim.NIL and want or nil)
end

T["motion_range()"]["nil when the marks are not set"] = function()
  local buf = fixture("a.lua", { "x" }, "lua")
  eq(require("duet.context").motion_range(buf, "line"), nil)
end

return T
