-- Integration tests of duet.show (issue #15), the documents the agent shows the user, and of
-- the `show` tool through the broker, in a child Neovim: content buffers, files shown
-- read-only, the document window of each layout, `q`, and the history `:Duet shown` reads.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a project with files, open in the first window, and `_G.show(opts)`.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project .. "/lua", "p")
  vim.fn.writefile({ "local a = 1", "return a" }, project .. "/a.lua")
  vim.fn.writefile({ "# Notes", "", "text" }, project .. "/lua/notes.md")
  vim.cmd.cd(project)
  _G.project = vim.fs.normalize(vim.uv.fs_realpath(project))
  vim.cmd.edit("a.lua")
  _G.code = vim.api.nvim_get_current_win()
  _G.S = require("duet.show")
  _G.show = function(opts)
    return _G.S.show(opts)
  end
  -- What a buffer is, as the tests compare it.
  _G.buf_info = function(buf)
    return {
      name = vim.api.nvim_buf_get_name(buf),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      filetype = vim.bo[buf].filetype,
      buftype = vim.bo[buf].buftype,
      bufhidden = vim.bo[buf].bufhidden,
      swapfile = vim.bo[buf].swapfile,
      modifiable = vim.bo[buf].modifiable,
    }
  end
  -- Whether `buf` has its own Normal-mode `q` mapping.
  _G.has_q = function(buf)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      if map.lhs == "q" then
        return true
      end
    end
    return false
  end
  -- The windows of the current tab showing `buf`.
  _G.wins_of = function(buf)
    return vim.tbl_filter(function(win)
      return vim.api.nvim_win_get_buf(win) == buf
    end, vim.api.nvim_tabpage_list_wins(0))
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE, { child.home .. "/project" })
    end,
    post_case = child.stop,
  },
})

-- Criterion 1 ------------------------------------------------------------------

T["content"] = MiniTest.new_set()

T["content"]["a scratch buffer duet://show/<title> with the content, in a split right of the code window"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "Summary", content = "# Summary\n\n| a | b |\n" }))
    local win = _G.wins_of(buf)[1]
    return {
      info = _G.buf_info(buf),
      layout = vim.fn.winlayout(),
      code = _G.code,
      win = win,
      wrap = vim.wo[win].wrap,
      linebreak = vim.wo[win].linebreak,
      current = vim.api.nvim_get_current_win() == _G.code,
      listed = vim.bo[buf].buflisted,
    }
  ]])
  eq(got.info, {
    name = "duet://show/Summary",
    lines = { "# Summary", "", "| a | b |" },
    filetype = "markdown",
    buftype = "nofile",
    bufhidden = "hide",
    swapfile = false,
    modifiable = false,
  })
  eq(got.layout, { "row", { { "leaf", got.code }, { "leaf", got.win } } })
  eq({ got.wrap, got.linebreak, got.current, got.listed }, { true, true, true, false })
end

T["content"]["filetype"] = MiniTest.new_set({
  parametrize = {
    { "markdown by default", {}, "markdown" },
    { "as given", { filetype = "lua" }, "lua" },
  },
})

T["content"]["filetype"]["%s"] = function(_, extra, want)
  local opts = vim.tbl_extend("force", { title = "t", content = "x" }, extra)
  eq(child.lua("return vim.bo[assert(_G.show(...))].filetype", { opts }), want)
end

T["content"]["empty content is one empty line; odd titles are kept in the name"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "empty", content = "" }))
    local b = assert(_G.show({ title = "a/b c?*", content = "x" }))
    return { _G.buf_info(a).lines, vim.api.nvim_buf_get_name(b) }
  ]])
  eq(got, { { "" }, "duet://show/a/b c?*" })
end

-- Criterion 2 ------------------------------------------------------------------

T["reuse"] = MiniTest.new_set()

T["reuse"]["the same title replaces the content in the same buffer and window"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "Report", content = "one\ntwo\nthree" }))
    local win = _G.wins_of(a)[1]
    vim.api.nvim_win_set_cursor(win, { 3, 0 })
    local b = assert(_G.show({ title = "Report", content = "new", filetype = "text" }))
    return {
      same = a == b,
      info = _G.buf_info(b),
      wins = #vim.api.nvim_tabpage_list_wins(0),
      same_win = _G.wins_of(b)[1] == win,
      cursor = vim.api.nvim_win_get_cursor(win),
      named = #vim.tbl_filter(function(buf)
        return vim.api.nvim_buf_get_name(buf):find("^duet://show/") ~= nil
      end, vim.api.nvim_list_bufs()),
    }
  ]])
  eq(got.info.lines, { "new" })
  eq(got.info.filetype, "text")
  eq(got.info.modifiable, false)
  eq({ got.same, got.wins, got.same_win, got.cursor, got.named }, { true, 2, true, { 1, 0 }, 1 })
end

T["reuse"]["reuse = false makes another buffer, (2), in the same document window"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "Report", content = "one" }))
    local b = assert(_G.show({ title = "Report", content = "two", reuse = false }))
    return {
      names = { vim.api.nvim_buf_get_name(a), vim.api.nvim_buf_get_name(b) },
      lines = { _G.buf_info(a).lines, _G.buf_info(b).lines },
      wins = #vim.api.nvim_tabpage_list_wins(0),
      shown = #_G.wins_of(b),
    }
  ]])
  eq(got, {
    names = { "duet://show/Report", "duet://show/Report (2)" },
    lines = { { "one" }, { "two" } },
    wins = 2,
    shown = 1,
  })
end

T["reuse"]["another title goes in the same document window"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "A", content = "a" }))
    local win = _G.wins_of(a)[1]
    local b = assert(_G.show({ title = "B", content = "b" }))
    return { #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_win_get_buf(win) == b }
  ]])
  eq(got, { 2, true })
end

-- Criterion 3 ------------------------------------------------------------------

T["path"] = MiniTest.new_set()

T["path"]["opens the real file read-only in the document window"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    local win = _G.wins_of(buf)[1]
    return {
      name = vim.api.nvim_buf_get_name(buf),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      readonly = vim.bo[buf].readonly,
      filetype = vim.bo[buf].filetype,
      buftype = vim.bo[buf].buftype,
      split = win ~= nil and win ~= _G.code,
      wins = #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, {
    name = child.lua_get("_G.project") .. "/lua/notes.md",
    lines = { "# Notes", "", "text" },
    readonly = true,
    filetype = "markdown",
    buftype = "",
    split = true,
    wins = 2,
  })
end

T["path"]["a file the user has loaded is shown as it is, not made read-only"] = function()
  local got = child.lua([[
    local before = vim.api.nvim_get_current_buf()
    local buf = assert(_G.show({ title = "a", path = _G.project .. "/a.lua" }))
    return { same = buf == before, readonly = vim.bo[buf].readonly, q = vim.fn.maparg("q", "n", false, true).buffer }
  ]])
  eq(got, { same = true, readonly = false, q = nil })
end

T["path"]["a relative path is relative to root"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "n", path = "notes.md", root = _G.project .. "/lua" }))
    return vim.api.nvim_buf_get_name(buf)
  ]])
  eq(got, child.lua_get("_G.project") .. "/lua/notes.md")
end

-- Criterion 5 ------------------------------------------------------------------

T["errors"] = MiniTest.new_set({
  parametrize = {
    { "no title", { content = "x" }, "show: title must be a non-empty string" },
    { "an empty title", { title = "", content = "x" }, "show: title must be a non-empty string" },
    { "a title of two lines", { title = "a\nb", content = "x" }, "show: title must be one line" },
    { "neither content nor path", { title = "t" }, "show: give exactly one of content and path" },
    {
      "both content and path",
      { title = "t", content = "x", path = "a.lua" },
      "show: give exactly one of content and path",
    },
    { "content not a string", { title = "t", content = 1 }, "show: content must be a string" },
    { "an empty path", { title = "t", path = "" }, "show: path must be a non-empty string" },
    { "a missing file", { title = "t", path = "nope.md" }, "show: no such file: %s/nope.md" },
    { "a directory", { title = "t", path = "lua" }, "show: %s/lua is a directory, not a file" },
    { "an empty filetype", { title = "t", content = "x", filetype = "" }, "show: filetype must be a non-empty string" },
    -- Review round 1, finding 2: Neovim rejects it (E474) once the buffer is named.
    {
      "a filetype Neovim rejects",
      { title = "t", content = "x", filetype = "plain text" },
      [[show: filetype "plain text" may have only letters, digits, '.', '_' and '-']],
    },
    {
      "a filetype with +",
      { title = "t", content = "x", filetype = "c++" },
      [[show: filetype "c++" may have only letters, digits, '.', '_' and '-']],
    },
    { "reuse not a boolean", { title = "t", content = "x", reuse = "yes" }, "show: reuse must be a boolean" },
    { "focus not a boolean", { title = "t", content = "x", focus = 1 }, "show: focus must be a boolean" },
  },
})

T["errors"]["%s"] = function(_, opts, want)
  local got = child.lua(
    [[
    local buf, err = _G.show(...)
    return { buf = buf, err = err, wins = #vim.api.nvim_tabpage_list_wins(0), history = #_G.S.list() }
  ]],
    { opts }
  )
  eq(got, { err = want:format(child.lua_get("_G.project")), wins = 1, history = 0 })
end

-- Criterion 6 ------------------------------------------------------------------

T["layout"] = MiniTest.new_set()

T["layout"]["float: a centered float with the title, which takes the focus and is reused"] = function()
  child.lua([[require("duet").setup({ show = { layout = "float", float = { width = 40, height = 10 } } })]])
  local got = child.lua([[
    local buf = assert(_G.show({ title = "Doc", content = "x" }))
    local win = vim.api.nvim_get_current_win()
    local cfg = vim.api.nvim_win_get_config(win)
    local other = assert(_G.show({ title = "Other", content = "y" }))
    return {
      shows = vim.api.nvim_win_get_buf(win) == other and buf ~= other,
      float = cfg.relative,
      size = { cfg.width, cfg.height },
      title = cfg.title,
      wins = #vim.api.nvim_tabpage_list_wins(0),
      title_after = vim.api.nvim_win_get_config(win).title,
      current = vim.api.nvim_get_current_win() == win,
    }
  ]])
  eq(got, {
    shows = true,
    float = "editor",
    size = { 40, 10 },
    title = { { " Doc " } },
    wins = 2,
    title_after = { { " Other " } },
    current = true,
  })
end

T["layout"]["tab: a new tab with no empty buffer left, reused by the next call"] = function()
  child.lua([[require("duet").setup({ show = { layout = "tab" } })]])
  local got = child.lua([[
    local bufs = #vim.api.nvim_list_bufs()
    local buf = assert(_G.show({ title = "Doc", content = "x" }))
    local tab = vim.api.nvim_get_current_tabpage()
    local after_first = { tabs = #vim.api.nvim_list_tabpages(), bufs = #vim.api.nvim_list_bufs() - bufs }
    vim.cmd.tabfirst()
    local other = assert(_G.show({ title = "Other", content = "y" }))
    return {
      first = after_first,
      tabs = #vim.api.nvim_list_tabpages(),
      same_tab = vim.api.nvim_get_current_tabpage() == tab,
      shows = vim.api.nvim_get_current_buf() == other,
      wins = #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, { first = { tabs = 2, bufs = 1 }, tabs = 2, same_tab = true, shows = true, wins = 1 })
end

T["layout"]["split: a floating agent terminal is hidden and the focus goes to the document"] = function()
  child.lua([[
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
  ]])
  local got = child.lua([[
    local buf = assert(_G.show({ title = "Doc", content = "x" }))
    return {
      visible = _G.s:is_visible(),
      current = vim.api.nvim_get_current_buf() == buf,
      wins = #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, { visible = false, current = true, wins = 2 })
end

T["layout"]["split: focus = true moves the focus to the document"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "t", content = "x", focus = true }))
    return { vim.api.nvim_get_current_buf() == buf, #vim.api.nvim_tabpage_list_wins(0) }
  ]])
  eq(got, { true, 2 })
end

-- Criterion 7 ------------------------------------------------------------------

T["q"] = MiniTest.new_set()

T["q"]["closes the document window of a content document"] = function()
  child.lua([[assert(_G.show({ title = "t", content = "x", focus = true }))]])
  child.type_keys("q")
  eq(child.lua_get("{ #vim.api.nvim_tabpage_list_wins(0), vim.api.nvim_get_current_win() == _G.code }"), { 1, true })
end

T["q"]["closes the document window of a file; elsewhere in that file it records a macro"] = function()
  child.lua([[_G.doc = assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))]])
  child.type_keys("q")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  -- The same buffer in a window that is not the document window: `q` is Vim's.
  child.lua([[vim.api.nvim_win_set_buf(0, _G.doc)]])
  child.type_keys("q", "a")
  eq(child.lua_get("vim.fn.reg_recording()"), "a")
  child.type_keys("q")
  eq(child.lua_get("vim.fn.reg_recording()"), "")
end

T["q"]["in the editor's only window leaves an empty buffer"] = function()
  child.lua([[
    assert(_G.show({ title = "t", content = "x", focus = true }))
    vim.cmd.only()
  ]])
  child.type_keys("q")
  eq(child.lua_get("{ #vim.api.nvim_list_wins(), vim.api.nvim_buf_get_name(0), vim.bo.buftype }"), { 1, "", "" })
end

-- Criterion 8 ------------------------------------------------------------------

T["history"] = MiniTest.new_set()

T["history"]["most recent first, one entry per title, at most max_history"] = function()
  local got = child.lua([[
    _G.S.max_history = 3
    for _, title in ipairs({ "a", "b", "c", "a", "d" }) do
      assert(_G.show({ title = title, content = title }))
    end
    assert(_G.show({ title = "n", path = "lua/notes.md" }))
    return vim.tbl_map(function(entry)
      return { entry.title, entry.content or entry.path }
    end, _G.S.list())
  ]])
  eq(got, { { "n", child.lua_get("_G.project") .. "/lua/notes.md" }, { "d", "d" }, { "a", "a" } })
  eq(child.lua_get([[require("duet.show").complete("")]]), { "n", "d", "a" })
  eq(child.lua_get([[require("duet.show").complete("d")]]), { "d" })
  -- Under the cap: showing "d" again moves it to the front, with no second entry.
  local titles = child.lua([[
    _G.S.max_history = 20
    assert(_G.show({ title = "d", content = "d2" }))
    return vim.tbl_map(function(entry)
      return entry.title
    end, _G.S.list())
  ]])
  eq(titles, { "d", "n", "a" })
end

T["history"]["reopen makes a wiped content buffer again and focuses it"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "Doc", content = "one\ntwo", filetype = "text" }))
    _G.S.close()
    vim.api.nvim_buf_delete(buf, { force = true })
    local again = assert(_G.S.reopen("Doc"))
    return { again ~= buf, _G.buf_info(again), vim.api.nvim_get_current_buf() == again }
  ]])
  eq(got[1], true)
  eq({ got[2].name, got[2].lines, got[2].filetype }, { "duet://show/Doc", { "one", "two" }, "text" })
  eq(got[3], true)
end

T["history"][":Duet shown <title> reopens; an unknown title or no history says so"] = function()
  child.cmd("Duet shown")
  eq(child.lua_get("_G.notes"), { { msg = "[duet] no documents shown yet", level = vim.log.levels.INFO } })
  child.lua([[
    assert(_G.show({ title = "My doc", content = "x" }))
    _G.S.close()
  ]])
  child.cmd("Duet shown My doc")
  eq(child.lua_get([[vim.api.nvim_buf_get_name(0)]]), "duet://show/My doc")
  child.cmd("Duet shown nope")
  eq(child.lua_get("_G.notes[2]"), { msg = "[duet] show: no document named 'nope'", level = vim.log.levels.ERROR })
  eq(child.lua_get([[vim.fn.getcompletion("Duet shown M", "cmdline")]]), { "My doc" })
end

-- Review round 1 ---------------------------------------------------------------

T["regressions"] = MiniTest.new_set()

T["regressions"]["a file duet loaded read-only is the user's again in another window: writable, no q"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "n", path = "lua/notes.md" }))
    local in_doc = { readonly = vim.bo[buf].readonly, q = _G.has_q(buf) }
    vim.api.nvim_set_current_win(_G.code)
    vim.cmd.buffer(buf)
    _G.wait(function()
      return not vim.bo[buf].readonly
    end)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "# Changed" })
    local ok, err = pcall(vim.cmd.write)
    return {
      in_doc = in_doc,
      readonly = vim.bo[buf].readonly,
      q = _G.has_q(buf),
      write = { ok, err },
      file = vim.fn.readfile(_G.project .. "/lua/notes.md")[1],
    }
  ]])
  eq(
    got,
    { in_doc = { readonly = true, q = true }, readonly = false, q = false, write = { true, "" }, file = "# Changed" }
  )
end

T["regressions"]["closing the document gives a file duet loaded back"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "n", path = "lua/notes.md" }))
    _G.S.close()
    return { vim.bo[buf].readonly, _G.has_q(buf), #vim.api.nvim_tabpage_list_wins(0) }
  ]])
  eq(got, { false, false, 1 })
end

T["regressions"]["a new buffer that fails is wiped: the title keeps its name"] = function()
  local got = child.lua([[
    local id = vim.api.nvim_create_autocmd("BufFilePost", {
      pattern = "duet://show/*",
      callback = function()
        error("no names today")
      end,
    })
    local buf, err = _G.show({ title = "T", content = "x" })
    vim.api.nvim_del_autocmd(id)
    local again = assert(_G.show({ title = "T", content = "y" }))
    return {
      failed = buf == nil and err:find("^show: cannot show T: ") ~= nil,
      name = vim.api.nvim_buf_get_name(again),
      named = #vim.tbl_filter(function(b)
        return vim.api.nvim_buf_get_name(b):find("^duet://show/") ~= nil
      end, vim.api.nvim_list_bufs()),
    }
  ]])
  eq(got, { failed = true, name = "duet://show/T", named = 1 })
end

T["regressions"]["the focus moved from Insert mode in a code buffer is in Normal mode"] = function()
  child.lua([[require("duet").setup({ show = { layout = "float" } })]])
  child.type_keys("i")
  eq(child.api.nvim_get_mode().mode, "i")
  child.lua([[_G.doc = assert(_G.show({ title = "t", content = "x" }))]])
  eq(
    h.wait(function()
      return child.api.nvim_get_mode().mode == "n"
    end),
    true
  )
  eq(child.lua_get("vim.api.nvim_get_current_buf() == _G.doc"), true)
  -- Typing is a Normal-mode motion, not text for the document (E21).
  child.type_keys("l")
  eq(child.lua_get("{ vim.v.errmsg, vim.api.nvim_buf_get_lines(_G.doc, 0, -1, false) }"), { "", { "x" } })
end

T["regressions"]["split: a floating terminal hidden while the focus is in a code window leaves it there"] = function()
  child.lua([[
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
    vim.api.nvim_set_current_win(_G.code)
  ]])
  local got = child.lua([[
    assert(_G.show({ title = "Doc", content = "x" }))
    return { visible = _G.s:is_visible(), current = vim.api.nvim_get_current_win() == _G.code }
  ]])
  eq(got, { visible = false, current = true })
end

T["regressions"]["tab: a failure goes back to the tab the call came from, with no tab left over"] = function()
  child.lua([[require("duet").setup({ show = { layout = "tab" } })]])
  local got = child.lua([[
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "duet://show/*",
      callback = function()
        error("not now")
      end,
    })
    local bufs = #vim.api.nvim_list_bufs()
    local buf, err = _G.show({ title = "A", content = "a" })
    local first = {
      failed = buf == nil and err ~= nil,
      tabs = #vim.api.nvim_list_tabpages(),
      current = vim.api.nvim_get_current_win() == _G.code,
      -- The document's own buffer stays (for the next call); no empty buffer of :tabnew.
      bufs = #vim.api.nvim_list_bufs() - bufs,
    }
    -- The document tab exists, the call comes from the first tab and fails to reuse it.
    vim.api.nvim_del_autocmd(id)
    assert(_G.show({ title = "A", content = "a" }))
    vim.cmd.tabfirst()
    id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "duet://show/*",
      callback = function()
        error("not now")
      end,
    })
    buf = _G.show({ title = "B", content = "b" })
    vim.api.nvim_del_autocmd(id)
    return {
      first = first,
      second = {
        failed = buf == nil,
        tabs = #vim.api.nvim_list_tabpages(),
        current = vim.api.nvim_get_current_win() == _G.code,
      },
    }
  ]])
  eq(got, {
    first = { failed = true, tabs = 1, current = true, bufs = 1 },
    second = { failed = true, tabs = 2, current = true },
  })
end

T["regressions"]["completion of titles with spaces"] = function()
  child.lua([[
    assert(_G.show({ title = "My doc", content = "x" }))
    assert(_G.show({ title = "My other doc", content = "y" }))
    assert(_G.show({ title = "Plan", content = "z" }))
  ]])
  local function complete(line)
    return child.lua_get("vim.fn.getcompletion(..., 'cmdline')", { line })
  end
  eq(complete("Duet shown M"), { "My other doc", "My doc" })
  eq(complete("Duet shown My "), { "other doc", "doc" })
  eq(complete("Duet shown My o"), { "other doc" })
  eq(complete("Duet shown My other d"), { "doc" })
  eq(complete("Duet shown Plan x"), {})
end

-- The tool ---------------------------------------------------------------------

T["tool"] = MiniTest.new_set()

T["tool"]["returns shown; bad arguments and JSON null are handled"] = function()
  local got = child.lua([[
    local broker = require("duet.broker")
    local function call(args)
      local id = assert(broker.submit("none", "show", args))
      local poll
      assert(_G.wait(function()
        poll = broker.poll(id)
        return poll.state ~= "pending"
      end))
      return poll
    end
    return {
      call({ title = "T", content = "x", path = vim.NIL, filetype = vim.NIL }),
      call({ title = "T", content = "x", path = "a.lua" }),
      call(vim.NIL),
    }
  ]])
  eq(got, {
    { state = "done", result = "shown" },
    { state = "error", result = "show: give exactly one of content and path" },
    { state = "error", result = "show: title must be a non-empty string" },
  })
end

return T
