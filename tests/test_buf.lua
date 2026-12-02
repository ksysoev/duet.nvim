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
  eq(child.lua("return _G.load()"), { vim.NIL, "swap file", "swap" })
  eq(child.lua("return vim.fn.bufexists(_G.path)"), 0)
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
  child.lua("_G.load()")
  child.lua([[_G.answer("q")]])
  child.lua("pcall(vim.cmd.edit, _G.path)")
  eq(child.lua("return _G.prompts"), 1)
end

T["load_file()"]["a SwapExists handler of the user's runs, but the load answers Quit"] = function()
  local copy = child.lua("return _G.leave_swap()")
  -- "o" (read-only) would load the buffer and make a new swap file.
  child.lua([[_G.answer("o")]])
  eq(child.lua("return _G.load()"), { vim.NIL, "swap file", "swap" })
  eq(child.lua("return { _G.prompts, vim.fn.bufexists(_G.path) }"), { 1, 0 })
  eq(child.lua("return vim.tbl_values(_G.swaps())"), { copy })
end

T["load_file()"]["another file's swap file, met by an :edit in an autocommand of the load, is not answered"] = function()
  local got = child.lua([[
    vim.fn.writefile({ "b" }, "b.lua")
    _G.leave_swap() -- for a.lua
    -- The user opens a.lua read-only ("o"), which the load's own Quit would undo.
    _G.answer("o")
    local a = vim.fn.bufadd(_G.path)
    vim.api.nvim_create_autocmd("BufReadPost", {
      pattern = "*/b.lua",
      once = true,
      nested = true,
      callback = function()
        vim.api.nvim_buf_call(a, function()
          pcall(vim.cmd, "silent edit")
        end)
      end,
    })
    local res = { require("duet.buf").load_file(vim.fn.getcwd() .. "/b.lua") }
    return { loaded = res[1] ~= nil, prompts = _G.prompts, a = vim.api.nvim_buf_is_loaded(a) }
  ]])
  eq(got, { loaded = true, prompts = 1, a = true })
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

return T
