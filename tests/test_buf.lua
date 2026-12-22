-- Unit tests of duet.buf: unique buffer names, scratch buffers, the lines of a read-only
-- buffer, text split into lines and word wrap (in process).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- load_file() runs in a child: a swap file and its prompt are per process.
local child = h.new_child()

-- Buffers a case made, wiped after it.
local made = {}

---A new buffer named `name`; unloaded (as `:bdelete` leaves it) with `unload`.
---@param name string
---@param unload? boolean
---@return integer
local function named(name, unload)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, name)
  if unload then
    vim.api.nvim_buf_delete(buf, { unload = true })
  end
  made[#made + 1] = buf
  return buf
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
    post_case = function()
      for _, buf in ipairs(made) do
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      made = {}
    end,
  },
})

T["unique_name()"] = MiniTest.new_set()

-- { case, buffers there ({ name, unloaded? }), base, name given }
for _, case in ipairs({
  { "free", {}, "duet://test/a", "duet://test/a" },
  { "taken once", { { "duet://test/a" } }, "duet://test/a", "duet://test/a (2)" },
  {
    "taken several times",
    { { "duet://test/a" }, { "duet://test/a (2)" }, { "duet://test/a (3)" } },
    "duet://test/a",
    "duet://test/a (4)",
  },
  { "taken by an unloaded buffer", { { "duet://test/a", true } }, "duet://test/a", "duet://test/a (2)" },
  {
    "a gap: the first free one",
    { { "duet://test/a" }, { "duet://test/a (3)" } },
    "duet://test/a",
    "duet://test/a (2)",
  },
  { "only a longer name taken", { { "duet://test/a/b" } }, "duet://test/a", "duet://test/a" },
  { "a pattern character in the name", { { "duet://test/[a]" } }, "duet://test/[a]", "duet://test/[a] (2)" },
}) do
  T["unique_name()"][case[1]] = function()
    for _, b in ipairs(case[2]) do
      named(b[1], b[2])
    end
    eq(require("duet.buf").unique_name(case[3]), case[4])
  end
end

T["unique_name()"]["set_unique_name() names the buffer and gives the name"] = function()
  named("duet://test/b")
  local buf = named("")
  eq(require("duet.buf").set_unique_name(buf, "duet://test/b"), "duet://test/b (2)")
  eq(vim.api.nvim_buf_get_name(buf), "duet://test/b (2)")
end

T["lines()"] = MiniTest.new_set()

for _, case in ipairs({
  { "empty text", "", {} },
  { "one line, no newline", "a", { "a" } },
  { "a trailing newline", "a\nb\n", { "a", "b" } },
  { "only a newline", "\n", { "" } },
  { "blank lines kept", "a\n\nb\n\n", { "a", "", "b", "" } },
  { "CRLF: the CR stays", "a\r\nb\r\n", { "a\r", "b\r" } },
}) do
  T["lines()"][case[1]] = function()
    eq(require("duet.buf").lines(case[2]), case[3])
  end
end

T["set_lines()"] = MiniTest.new_set()

T["set_lines()"]["replaces the lines of a read-only buffer, left read-only and unmodified"] = function()
  local buf = named("")
  vim.bo[buf].modifiable = false
  require("duet.buf").set_lines(buf, { "x", "y" })
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "x", "y" })
  eq({ vim.bo[buf].modifiable, vim.bo[buf].modified }, { false, false })
end

T["set_lines()"]["raises the error, the buffer left read-only"] = function()
  local buf = named("")
  vim.bo[buf].modifiable = false
  local ok, err = pcall(require("duet.buf").set_lines, buf, { "a\nb" })
  eq(ok, false)
  eq(tostring(err):find("newline", 1, true) ~= nil, true)
  eq(vim.bo[buf].modifiable, false)
end

T["scratch()"] = MiniTest.new_set()

T["scratch()"]["defaults: an unlisted, read-only nofile buffer, hidden when its window closes"] = function()
  local buf = require("duet.buf").scratch()
  made[#made + 1] = buf
  local bo = vim.bo[buf]
  eq(
    { bo.buftype, bo.bufhidden, bo.swapfile, bo.buflisted, bo.modifiable, bo.modified, bo.filetype },
    { "nofile", "hide", false, false, false, false, "" }
  )
  eq(vim.api.nvim_buf_get_name(buf), "")
end

T["scratch()"]["with a name, lines, a filetype and options"] = function()
  named("duet://test/s")
  local buf = require("duet.buf").scratch({
    name = "duet://test/s",
    lines = { "one", "two" },
    filetype = "markdown",
    buftype = "acwrite",
    bufhidden = "wipe",
    modifiable = true,
  })
  made[#made + 1] = buf
  local bo = vim.bo[buf]
  eq(vim.api.nvim_buf_get_name(buf), "duet://test/s (2)")
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "one", "two" })
  eq(
    { bo.buftype, bo.bufhidden, bo.modifiable, bo.modified, bo.filetype },
    { "acwrite", "wipe", true, false, "markdown" }
  )
end

T["scratch()"]["read-only with lines"] = function()
  local buf = require("duet.buf").scratch({ lines = { "a" } })
  made[#made + 1] = buf
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "a" })
  eq({ vim.bo[buf].modifiable, vim.bo[buf].modified }, { false, false })
end

T["scratch()"]["a step that fails wipes the buffer, which frees its name, and raises"] = function()
  local before = vim.api.nvim_list_bufs()
  -- Lines that cannot be set fail after the buffer is named.
  local ok, err = pcall(require("duet.buf").scratch, { name = "duet://test/f", lines = { "a\nb" } })
  eq(ok, false)
  eq(tostring(err):find("newline", 1, true) ~= nil, true)
  eq(vim.api.nvim_list_bufs(), before)
  eq(require("duet.buf").unique_name("duet://test/f"), "duet://test/f")
end

T["wrap()"] = MiniTest.new_set()

T["wrap()"]["cuts at spaces, and a long word where it must"] = function()
  local wrap = require("duet.buf").wrap
  eq(wrap("one two three four", 9), { "one two", "three", "four" })
  eq(wrap("abcdefghij xy", 4), { "abcd", "efgh", "ij", "xy" })
  eq(wrap("a\n\nb", 10), { "a", "", "b" })
  eq(wrap("ééé ü", 4), { "ééé", "ü" })
end

T["wrap()"]["keeps a line's indent on each of its pieces"] = function()
  local wrap = require("duet.buf").wrap
  eq(wrap("top\n  indented text here", 10), { "top", "  indented", "  text", "  here" })
  eq(wrap("\tx", 20), { "        x" })
  eq(wrap("   ", 10), { "" })
end

T["wrap()"]["a character wider than the room is a row of its own, with no empty row after it"] = function()
  local wrap = require("duet.buf").wrap
  eq(wrap("漢", 1), { "漢" })
  eq(wrap("a 漢字", 1), { "a", "漢", "字" })
  eq(wrap("x\n漢", 1), { "x", "漢" })
end

T["wrap()"]["cuts a long word by its prefix's width: combining marks, joined emoji, wide characters"] = function()
  local wrap = require("duet.buf").wrap
  -- e + U+0301 is one cell wide: "abé" fits three cells.
  eq(wrap("abe\204\129cde\204\129fg", 3), { "abe\204\129", "cde\204\129", "fg" })
  -- A ZWJ family is one glyph two cells wide: it stays whole, next to the letter before it.
  eq(wrap("x👨‍👩‍👧y👨‍👩‍👧zw", 3), { "x👨‍👩‍👧", "y👨‍👩‍👧", "zw" })
  eq(wrap(("漢字かな"):rep(3), 5), { "漢字", "かな", "漢字", "かな", "漢字", "かな" })
end

T["wrap()"]["cuts a long run without spaces in one pass"] = function()
  local text = ("漢"):rep(4000)
  local started = vim.uv.hrtime()
  local lines = require("duet.buf").wrap(text, 60)
  local ms = (vim.uv.hrtime() - started) / 1e6
  eq(#lines, 134)
  eq(lines[1], ("漢"):rep(30))
  -- About 20 ms; the bound is loose for CI. Cutting from the end of the word took 10 s.
  eq(ms < 1000, true)
end

T["scratch()"]["names it and sets its lines before the filetype, so FileType sees them"] = function()
  local seen
  local group = vim.api.nvim_create_augroup("duet_test_buf", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "duet_test_order",
    callback = function(ev)
      seen = {
        vim.api.nvim_buf_get_name(ev.buf),
        vim.api.nvim_buf_get_lines(ev.buf, 0, -1, false),
        vim.bo[ev.buf].modifiable,
      }
    end,
  })
  local buf = require("duet.buf").scratch({ name = "duet://test/o", lines = { "l" }, filetype = "duet_test_order" })
  made[#made + 1] = buf
  vim.api.nvim_del_augroup_by_id(group)
  eq(seen, { "duet://test/o", { "l" }, false })
end

T["load_file()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.fn.chdir(child.home)
      child.lua([[
        vim.fn.writefile({ "one", "two" }, "a.lua")
        _G.path = vim.fn.getcwd() .. "/a.lua"
        -- Leave a swap file for a.lua, as another Neovim would; it gives its bytes, and the
        -- swap dir's files are in _G.swaps().
        _G.leave_swap = function()
          vim.o.directory = vim.fn.getcwd() .. "/swap//"
          vim.fn.mkdir(vim.o.directory, "p")
          vim.o.swapfile = true
          vim.o.updatecount = 200
          vim.cmd.edit("a.lua")
          vim.cmd.preserve()
          local swap = vim.fn.swapname("%")
          local copy = vim.fn.readblob(swap)
          vim.cmd("bwipeout!")
          vim.fn.writefile(copy, swap)
          _G.swap = swap
          return copy
        end
        _G.swaps = function()
          local got = {}
          for _, name in ipairs(vim.fn.readdir(vim.o.directory)) do
            got[name] = vim.fn.readblob(vim.o.directory .. name)
          end
          return got
        end
        -- The user's own answer to the prompt, counted in _G.prompts.
        _G.prompts = 0
        _G.answer = function(choice)
          vim.api.nvim_create_autocmd("SwapExists", {
            callback = function()
              _G.prompts = _G.prompts + 1
              vim.v.swapchoice = choice
            end,
          })
        end
        _G.load = function()
          return { require("duet.buf").load_file(_G.path) }
        end
      ]])
    end,
    post_once = child.stop,
  },
})

T["load_file()"]["loads a file, its lines read, in no window"] = function()
  local got = child.lua([[
    local buf = _G.load()[1]
    return {
      loaded = vim.api.nvim_buf_is_loaded(buf),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      current = vim.api.nvim_get_current_buf() == buf,
    }
  ]])
  eq(got, { loaded = true, lines = { "one", "two" }, current = false })
end

T["load_file()"]["gives a loaded buffer as it is"] = function()
  local got = child.lua([[
    vim.cmd.edit(_G.path)
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "changed" })
    local again = _G.load()[1]
    return { again == buf, vim.api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].modified }
  ]])
  eq(got, { true, { "changed" }, true })
end

T["load_file()"]["a swap file: no buffer, no prompt, no message and no new swap file"] = function()
  local copy = child.lua("return _G.leave_swap()")
  child.cmd("messages clear")
  local bufs = child.lua("return #vim.api.nvim_list_bufs()")
  local got = child.lua([[
    local res = _G.load()
    return { res[1], vim.uv.fs_realpath(res[2]) == vim.uv.fs_realpath(_G.swap), res[3] }
  ]])
  eq(got, { vim.NIL, true, "swap" })
  eq(child.lua("return vim.fn.bufexists(_G.path)"), 0)
  -- No other buffer in its place (an `:edit` answered Quit would leave a "[No Name]").
  eq(child.lua("return #vim.api.nvim_list_bufs()"), bufs)
  eq(child.lua("return vim.tbl_values(_G.swaps())"), { copy })
  eq(child.lua("return vim.fn.execute('messages')"), "")
  eq(child.lua("return vim.fn.mode()"), "n")
end

T["load_file()"]["a swap file of a buffer there unloaded: the buffer stays, unloaded"] = function()
  child.lua("_G.leave_swap()")
  local got = child.lua([[
    local buf = vim.fn.bufadd(_G.path)
    local res = _G.load()
    return { res[1], res[3], vim.api.nvim_buf_is_valid(buf), vim.api.nvim_buf_is_loaded(buf) }
  ]])
  eq(got, { vim.NIL, "swap", true, false })
end

T["load_file()"]["the user's :edit afterwards still gets the swap file's prompt"] = function()
  child.lua("_G.leave_swap()")
  child.lua([[_G.answer("q")]])
  child.lua("_G.load()")
  -- The load itself asks nothing, not even the user's SwapExists handler.
  eq(child.lua("return _G.prompts"), 0)
  child.lua("pcall(vim.cmd.edit, _G.path)")
  eq(child.lua("return _G.prompts"), 1)
end

T["load_file()"]["keeps the current directory with 'autochdir'"] = function()
  local got = child.lua([[
    vim.fn.mkdir("sub", "p")
    vim.fn.writefile({ "b" }, "sub/b.lua")
    vim.o.autochdir = true
    local cwd = vim.fn.getcwd()
    local buf = require("duet.buf").load_file(cwd .. "/sub/b.lua")
    return { buf and vim.api.nvim_buf_is_loaded(buf), vim.fn.getcwd() == cwd }
  ]])
  eq(got, { true, true })
end

T["load_file()"]["an autocommand that fails does not fail a load that read the file"] = function()
  local got = child.lua([[
    vim.api.nvim_create_autocmd("BufReadPre", {
      pattern = "*/a.lua",
      callback = function()
        error("cannot read")
      end,
    })
    local res = _G.load()
    local buf = res[1]
    return { type(buf), res[2], vim.api.nvim_buf_is_loaded(buf), vim.api.nvim_buf_line_count(buf) > 0 }
  ]])
  eq(got, { "number", vim.NIL, true, true })
end

T["away_from_terminal()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.o.columns = 120
      child.o.lines = 30
      child.fn.chdir(child.home)
      child.lua([[
        vim.fn.writefile({ "one", "two" }, "a.lua")
        -- A terminal 40 columns wide on the right, current, whose job prints its pty's size
        -- at start and on each resize (SIGWINCH).
        vim.cmd("vsplit | wincmd l | enew | vertical resize 40")
        vim.wo.winfixwidth = true
        vim.fn.jobstart({ "sh", "-c", "trap 'echo size $(stty size)' WINCH; echo size $(stty size); "
          .. "while :; do sleep 0.05; done" }, { term = true })
        _G.term = vim.api.nvim_get_current_buf()
        _G.sizes = function()
          local got = {}
          for _, line in ipairs(vim.api.nvim_buf_get_lines(_G.term, 0, -1, false)) do
            got[#got + 1] = line:match("^size %d+ (%d+)$")
          end
          return got
        end
      ]])
      h.wait(function()
        return #child.lua_get("_G.sizes()") > 0
      end)
    end,
    post_once = child.stop,
  },
})

T["away_from_terminal()"]["a terminal's pty keeps its window's width when duet makes a buffer"] = function()
  local cases = {
    {
      "scratch() with a filetype",
      [[require("duet.buf").scratch({ name = "duet://x", lines = { "a" }, filetype = "markdown" })]],
    },
    { "load_file()", [[require("duet.buf").load_file(vim.fn.getcwd() .. "/a.lua")]] },
    {
      "a filetype set inside it",
      [[
      local buf = vim.api.nvim_create_buf(false, true)
      require("duet.buf").away_from_terminal(function() vim.bo[buf].filetype = "lua" end)]],
    },
  }
  for _, case in ipairs(cases) do
    child.lua(case[2])
    -- The terminal stays current.
    eq({ case[1], child.api.nvim_get_current_buf() }, { case[1], child.lua_get("_G.term") })
  end
  -- A resize the job prints comes within its loop's 50 ms.
  h.settle(300)
  eq(child.lua_get("_G.sizes()"), { "40" })
end

T["away_from_terminal()"]["gives fn's value or its error; with only terminals in the tab, runs fn as is"] = function()
  eq(child.lua([[return require("duet.buf").away_from_terminal(function() return vim.bo.buftype end)]]), "")
  -- fn's error as it raised it, a table too.
  eq(
    child.lua([[
      local ok, err = pcall(require("duet.buf").away_from_terminal, function() error({ message = "boom" }) end)
      local ok2, err2 = pcall(require("duet.buf").away_from_terminal, function() error("bang", 0) end)
      return { ok, err.message, ok2, err2 }
    ]]),
    { false, "boom", false, "bang" }
  )
  -- An autocommand's error is shown, as Neovim does outside it, and fails nothing.
  eq(
    child.lua([[
      vim.api.nvim_create_autocmd("FileType", { pattern = "markdown", callback = function() error("hook") end })
      local ok, buf = pcall(require("duet.buf").scratch, { filetype = "markdown" })
      local value = require("duet.buf").away_from_terminal(function()
        vim.bo[vim.api.nvim_create_buf(false, true)].filetype = "markdown"
        return "after"
      end)
      return { ok, vim.api.nvim_buf_is_valid(buf), value, vim.fn.execute("messages"):find("hook", 1, true) ~= nil }
    ]]),
    { true, true, "after", true }
  )
  child.cmd("only")
  eq(child.lua([[return require("duet.buf").away_from_terminal(function() return vim.bo.buftype end)]]), "terminal")
end

-- swap_file() finds the name Neovim's own :edit gives the swap file, for each kind of
-- 'directory' entry: a swap file is made by an :edit, then found again with the buffer gone.
T["swap_file()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.fn.chdir(child.home)
      child.lua([[
        vim.fn.mkdir("d/sub", "p")
        vim.fn.mkdir("real", "p")
        vim.fn.mkdir("swaps", "p")
        vim.fn.writefile({ "a" }, "d/sub/f.txt")
        vim.fn.writefile({ "b" }, "real/g.txt")
        vim.uv.fs_symlink(vim.fn.getcwd() .. "/real/g.txt", "d/link.txt")
        vim.o.swapfile = true
        vim.o.updatecount = 200
        -- The swap file Neovim makes for `rel` with 'directory' `dir`, left as another
        -- Neovim's; then what swap_file() finds, both as real paths.
        _G.check = function(dir, rel)
          vim.o.directory = dir
          local path = vim.fn.getcwd() .. "/" .. rel
          vim.cmd("silent edit " .. vim.fn.fnameescape(path))
          local swap = vim.fn.swapname("%")
          vim.cmd.preserve()
          local copy = vim.fn.readblob(swap)
          vim.cmd("bwipeout!")
          vim.fn.writefile(copy, swap)
          local found = require("duet.buf").swap_file(path)
          return { vim.uv.fs_realpath(swap), found and vim.uv.fs_realpath(found) }
        end
      ]])
    end,
    post_once = child.stop,
  },
})

local DIRS = {
  { "a directory with //: the full path", "%s/swaps//" },
  { "a directory: the file's name", "%s/swaps" },
  { "the file's own directory (.): a dot first", "." },
  { "relative to the file's directory (./)", "./" },
  { "the first of two that exist", "%s/swaps//,%s/d" },
  { "past one that does not exist", "%s/none//,%s/swaps//" },
}
for _, case in ipairs(DIRS) do
  for _, rel in ipairs({ "d/sub/f.txt", "d/link.txt" }) do
    T["swap_file()"][("%s, %s"):format(case[1], rel)] = function()
      local home = child.lua("return vim.fn.getcwd()")
      local dir = case[2]:gsub("%%s", home)
      local got = child.lua("return _G.check(...)", { dir, rel })
      eq(got[2], got[1])
    end
  end
end

T["swap_file()"]["none: no swap file, 'noswapfile', or another file's swap file of that name"] = function()
  local got = child.lua([[
    local B = require("duet.buf")
    local path = vim.fn.getcwd() .. "/d/sub/f.txt"
    vim.o.directory = vim.fn.getcwd() .. "/swaps"
    local none = B.swap_file(path)
    -- Another f.txt's swap file in the same directory, with the same name.
    vim.fn.mkdir("other", "p")
    vim.fn.writefile({ "o" }, "other/f.txt")
    vim.cmd("silent edit other/f.txt")
    vim.cmd.preserve()
    local swap = vim.fn.swapname("%")
    local copy = vim.fn.readblob(swap)
    vim.cmd("bwipeout!")
    vim.fn.writefile(copy, swap)
    local others = B.swap_file(path)
    -- The current buffer's own 'noswapfile' (a scratch or terminal buffer) is not the one
    -- a file loaded now gets.
    vim.bo.swapfile = false
    local found = B.swap_file(vim.fn.getcwd() .. "/other/f.txt") ~= nil
    local own = B.swap_file(vim.fn.getcwd() .. "/other/f.txt") ~= nil
    -- 'shortmess' "A": Neovim asks nothing, and loads the file.
    vim.go.shortmess = vim.go.shortmess .. "A"
    local short = B.swap_file(vim.fn.getcwd() .. "/other/f.txt")
    vim.go.shortmess = vim.go.shortmess:gsub("A", "")
    vim.o.swapfile = false
    local off = B.swap_file(vim.fn.getcwd() .. "/other/f.txt")
    return {
      none = none or false,
      others = others or false,
      own = own,
      found = found,
      short = short or false,
      off = off or false,
    }
  ]])
  eq(got, { none = false, others = false, own = true, found = true, short = false, off = false })
end

-- A swap file of a Neovim that was killed: with changes in it Neovim asks (the crash the
-- issue is about); without, it deletes it silently on load, and so does duet's load.
T["swap_file()"]["a killed Neovim's swap file: found with changes, else loaded and deleted"] = function()
  local got = child.lua([[
    vim.o.directory = vim.fn.getcwd() .. "/swaps//"
    local function killed(rel, change)
      local path = vim.fn.getcwd() .. "/" .. rel
      local cmd = "set directory=" .. vim.o.directory .. " updatecount=200 | edit " .. path
      if change then
        cmd = cmd .. " | call setline(1, 'changed')"
      end
      cmd = cmd .. " | preserve | call writefile([], '" .. path .. ".ready')"
      local job = vim.fn.jobstart({ vim.v.progpath, "--clean", "--headless", "-c", cmd })
      _G.wait(function()
        return vim.uv.fs_stat(path .. ".ready") ~= nil
      end)
      vim.uv.kill(vim.fn.jobpid(job), "sigkill")
      vim.fn.jobwait({ job })
      return path
    end
    local dirty = killed("d/sub/f.txt", true)
    local clean = killed("real/g.txt", false)
    local B = require("duet.buf")
    local found_dirty = B.swap_file(dirty) ~= nil
    local found = B.swap_file(clean)
    -- What Neovim keeps in the swap file, shown when the case fails.
    local info = found and vim.inspect({ vim.fn.swapinfo(found), vim.uv.os_gethostname() })
    local buf = B.load_file(clean)
    if buf then
      vim.api.nvim_buf_delete(buf, {})
    end
    return {
      dirty = found_dirty,
      clean = info or false,
      loaded = buf ~= nil,
      left = #vim.tbl_filter(function(name)
        return name:find("g.txt", 1, true) ~= nil
      end, vim.fn.readdir("swaps")),
    }
  ]])
  eq(got, { dirty = true, clean = false, loaded = true, left = 0 })
end

return T
