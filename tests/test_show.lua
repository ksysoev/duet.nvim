-- Integration tests of duet.show (issue #15), the documents the agent shows the user, and of
-- the `show` tool through the broker, in a child Neovim: content buffers, files shown
-- read-only, the document window of each layout, `q`, and the list of recent documents
-- `:Duet history` reads.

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
  -- Let the callbacks scheduled so far run (vim.schedule runs them in order).
  _G.flush = function()
    local done = false
    vim.schedule(function()
      done = true
    end)
    _G.wait(function()
      return done
    end)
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

T["content"]["a scratch buffer duet://show/<title> with the content, in the code window's place"] = function()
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
  eq(got.layout, { "leaf", got.code })
  eq(got.win, got.code)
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
  eq({ got.same, got.wins, got.same_win, got.cursor, got.named }, { true, 1, true, { 1, 0 }, 1 })
end

T["reuse"]["reuse = false makes another buffer, (2), in the same document window"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "Report", content = "one" }))
    local doc = _G.wins_of(a)[1]
    -- The first one stays while another window shows it (see "regressions").
    vim.cmd.split()
    vim.api.nvim_win_set_buf(0, a)
    local b = assert(_G.show({ title = "Report", content = "two", reuse = false }))
    return {
      names = { vim.api.nvim_buf_get_name(a), vim.api.nvim_buf_get_name(b) },
      lines = { _G.buf_info(a).lines, _G.buf_info(b).lines },
      in_doc = vim.api.nvim_win_get_buf(doc) == b,
      shown = #_G.wins_of(b),
    }
  ]])
  eq(got, {
    names = { "duet://show/Report", "duet://show/Report (2)" },
    lines = { { "one" }, { "two" } },
    in_doc = true,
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
  eq(got, { 1, true })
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
      in_code = win == _G.code,
      wins = #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, {
    name = child.lua_get("_G.project") .. "/lua/notes.md",
    lines = { "# Notes", "", "text" },
    readonly = true,
    filetype = "markdown",
    buftype = "",
    in_code = true,
    wins = 1,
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

T["path"]["a file named $NAME while NAME is set, relative or absolute (#189)"] = function()
  local got = child.lua([[
    -- Expanded, the name would be a.lua, which exists.
    vim.fn.writefile({ "literal" }, _G.project .. "/$DUET_T189.lua")
    vim.env.DUET_T189 = "a"
    local function shown(title, path)
      local buf = assert(_G.show({ title = title, path = path, root = _G.project }))
      return { vim.api.nvim_buf_get_name(buf), vim.api.nvim_buf_get_lines(buf, 0, -1, false) }
    end
    return { shown("rel", "$DUET_T189.lua"), shown("abs", _G.project .. "/$DUET_T189.lua") }
  ]])
  local want = { child.lua_get("_G.project") .. "/$DUET_T189.lua", { "literal" } }
  eq(got, { want, want })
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
    -- Review round 2, findings 1 and 7.
    { "a device, not a regular file", { title = "t", path = "/dev/null" }, "show: /dev/null is not a regular file" },
    { "a title of only spaces", { title = "  \t ", content = "x" }, "show: title must be a non-empty string" },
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
  eq(got, { visible = false, current = true, wins = 1 })
end

T["layout"]["split: focus = true moves the focus to the document"] = function()
  local got = child.lua([[
    vim.cmd("botright vsplit | enew | setlocal buftype=nofile")
    local buf = assert(_G.show({ title = "t", content = "x", focus = true }))
    return {
      vim.api.nvim_get_current_buf() == buf,
      vim.api.nvim_get_current_win() == _G.code,
      #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, { true, true, 2 })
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
  -- The file in a window that is not the document window: `q` is Vim's.
  child.lua([[vim.cmd.edit("lua/notes.md")]])
  child.type_keys("q", "a")
  eq(child.lua_get("vim.fn.reg_recording()"), "a")
  child.type_keys("q")
  eq(child.lua_get("vim.fn.reg_recording()"), "")
end

T["q"]["in the editor's only window leaves an empty buffer"] = function()
  child.lua([[
    -- The code window fixes its buffer: the document splits from it.
    vim.wo[_G.code].winfixbuf = true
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

T["history"]["each entry has the time it was last shown; a show with listed = false is not listed"] = function()
  local got = child.lua([[
    local function now()
      local t = vim.uv.clock_gettime("realtime")
      return t.sec + t.nsec / 1e9
    end
    local before = now()
    assert(_G.show({ title = "a", content = "a" }))
    local a = _G.S.list()[1].time
    assert(_G.show({ title = "b", content = "b" }))
    local unlisted = assert(_G.S.show({ title = "n", path = "lua/notes.md" }, { listed = false }))
    local list = _G.S.list()
    return {
      titles = vim.tbl_map(function(entry) return entry.title end, list),
      ordered = before <= a and a <= list[1].time and list[1].time <= now(),
      shown = #vim.fn.win_findbuf(unlisted) > 0,
      readonly = vim.bo[unlisted].readonly,
    }
  ]])
  eq(got, { titles = { "b", "a" }, ordered = true, shown = true, readonly = true })
end

T["history"]["an unlisted content document is wiped once no window shows it"] = function()
  local got = child.lua([[
    local buf = assert(_G.S.show({ title = "n", content = "x" }, { listed = false }))
    local listed = #_G.S.list()
    _G.S.close()
    return { listed = listed, valid = vim.api.nvim_buf_is_valid(buf) }
  ]])
  eq(got, { listed = 0, valid = false })
end

T["history"]["an unlisted content show leaves the listed document of the same title alone"] = function()
  local got = child.lua([[
    local listed = assert(_G.show({ title = "t", content = "listed" }))
    local unlisted = assert(_G.S.show({ title = "t", content = "unlisted" }, { listed = false }))
    return {
      other = unlisted ~= listed,
      lines = vim.api.nvim_buf_get_lines(listed, 0, -1, false),
      bufhidden = vim.bo[listed].bufhidden,
      titles = vim.tbl_map(function(entry) return entry.title end, _G.S.list()),
    }
  ]])
  eq(got, { other = true, lines = { "listed" }, bufhidden = "hide", titles = { "t" } })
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

T["history"][":Duet history <title> reopens; an unknown title or no history says so"] = function()
  child.cmd("Duet history")
  eq(
    child.lua_get("_G.notes[1].msg"):match("^%[duet%] history: no documents shown and no reviews saved for ") ~= nil,
    true
  )
  child.lua([[
    assert(_G.show({ title = "My doc", content = "x" }))
    _G.S.close()
  ]])
  child.cmd("Duet history My doc")
  eq(child.lua_get([[vim.api.nvim_buf_get_name(0)]]), "duet://show/My doc")
  child.cmd("Duet history nope")
  eq(child.lua_get("_G.notes[2]"), { msg = "[duet] history: no document named 'nope'", level = vim.log.levels.ERROR })
  eq(child.lua_get([[vim.fn.getcompletion("Duet history M", "cmdline")]]), { "My doc" })
end

-- Review round 1 ---------------------------------------------------------------

T["regressions"] = MiniTest.new_set()

T["regressions"]["a file duet loaded read-only is the user's again in another window: writable, no q"] = function()
  local got = child.lua([[
    -- A second code window, current, which the document takes.
    vim.cmd.vsplit()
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
    -- The buffer duet loaded goes with the document (manual run, M1): an :edit loads the
    -- file as the user's.
    local gone = not vim.api.nvim_buf_is_valid(buf)
    vim.cmd.edit("lua/notes.md")
    local file = vim.api.nvim_get_current_buf()
    return { gone, vim.bo[file].readonly, _G.has_q(file), #vim.api.nvim_tabpage_list_wins(0) }
  ]])
  eq(got, { true, false, false, 1 })
end

T["regressions"]["a file document closed with q and reopened with :Duet history is read-only with q again"] = function()
  child.lua([[_G.doc = assert(_G.show({ title = "notes", path = "lua/notes.md", focus = true }))]])
  child.type_keys("q")
  child.cmd("Duet history notes")
  local got = child.lua([[
    local buf = vim.api.nvim_get_current_buf()
    return {
      name = vim.api.nvim_buf_get_name(buf),
      readonly = vim.bo[buf].readonly,
      q = _G.has_q(buf),
      doc = _G.S.is_document_window(vim.api.nvim_get_current_win()),
    }
  ]])
  eq(got, { name = child.lua_get("_G.project") .. "/lua/notes.md", readonly = true, q = true, doc = true })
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
  eq(complete("Duet history M"), { "My other doc", "My doc" })
  eq(complete("Duet history My "), { "other doc", "doc" })
  eq(complete("Duet history My o"), { "other doc" })
  eq(complete("Duet history My other d"), { "doc" })
  eq(complete("Duet history Plan x"), {})
end

-- Review round 2 ---------------------------------------------------------------

T["regressions 2"] = MiniTest.new_set()

T["regressions 2"]["a split of the document window gives the file duet loaded back"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))
    -- The check scheduled when it entered the document window runs first.
    _G.flush()
    assert(vim.bo[buf].readonly)
    vim.cmd.split()
    _G.wait(function()
      return not vim.bo[buf].readonly
    end)
    return { vim.bo[buf].readonly, _G.has_q(buf) }
  ]])
  eq(got, { false, false })
end

T["regressions 2"]["a split that fails keeps the floating agent terminal shown and focused"] = function()
  child.lua([[
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
  ]])
  local got = child.lua([[
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "duet://show/*",
      callback = function()
        error("not now")
      end,
    })
    local buf = _G.show({ title = "Doc", content = "x" })
    vim.api.nvim_del_autocmd(id)
    return {
      failed = buf == nil,
      visible = _G.s:is_visible(),
      current = vim.api.nvim_get_current_win() == _G.s:window(),
    }
  ]])
  eq(got, { failed = true, visible = true, current = true })
end

T["regressions 2"]["a focus that cannot move is no failure: the document is shown and in the history"] = function()
  child.lua([[require("duet").setup({ show = { layout = "float" } })]])
  local got = child.lua([[
    local id = vim.api.nvim_create_autocmd("WinEnter", {
      callback = function()
        if vim.api.nvim_buf_get_name(0):find("^duet://show/") then
          error("no entry")
        end
      end,
    })
    local buf, err = _G.show({ title = "Doc", content = "x" })
    vim.api.nvim_del_autocmd(id)
    return { ok = buf ~= nil, err = err, history = #_G.S.list(), shown = buf and #vim.fn.win_findbuf(buf) }
  ]])
  eq(got, { ok = true, history = 1, shown = 1 })
end

T["regressions 2"]["a file that failed to show is not a document: neither read-only nor reused as one"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "A", content = "a" }))
    local doc = _G.wins_of(a)[1]
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "*/notes.md",
      callback = function()
        -- Not while it loads: when it goes in the document window.
        if vim.api.nvim_get_current_win() == doc then
          error("not now")
        end
      end,
    })
    local buf = _G.show({ title = "n", path = "lua/notes.md" })
    vim.api.nvim_del_autocmd(id)
    local path = _G.project .. "/lua/notes.md"
    -- The user edits the file in that window: it is theirs, not a document.
    vim.api.nvim_win_call(doc, function()
      vim.cmd.edit(vim.fn.fnameescape(path))
    end)
    local file = vim.fn.bufnr(path)
    local after = { readonly = vim.bo[file].readonly, q = _G.has_q(file) }
    -- B takes the window as a code window, and gives the file back on close.
    local b = assert(_G.show({ title = "B", content = "b" }))
    local took = vim.api.nvim_win_get_buf(doc) == b
    _G.S.close()
    return {
      failed = buf == nil,
      after = after,
      took = took,
      back = vim.api.nvim_win_get_buf(doc) == file,
      readonly = vim.bo[file].readonly,
    }
  ]])
  eq(got, { failed = true, after = { readonly = false, q = false }, took = true, back = true, readonly = false })
end

T["regressions 2"]["q says why the document window cannot be closed"] = function()
  child.lua([[
    vim.o.hidden = false
    _G.doc = assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))
    vim.api.nvim_buf_set_lines(_G.doc, 0, 1, false, { "changed" })
  ]])
  child.type_keys("q")
  local got = child.lua([[
    return {
      shown = #vim.fn.win_findbuf(_G.doc),
      note = _G.notes[#_G.notes] and _G.notes[#_G.notes].msg,
      readonly = vim.bo[_G.doc].readonly,
    }
  ]])
  eq(got.shown, 1)
  eq(got.readonly, true)
  eq(got.note:find("show: cannot close the document: .*E37") ~= nil, true)
end

T["regressions 2"]["a title is trimmed and its runs of spaces are one, so :Duet history names it"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "  My \t  doc ", content = "x" }))
    _G.S.close()
    vim.cmd("Duet history My   doc")
    return {
      name = vim.api.nvim_buf_get_name(buf),
      title = _G.S.list()[1].title,
      current = vim.api.nvim_get_current_buf() == buf,
      complete = vim.fn.getcompletion("Duet history My d", "cmdline"),
    }
  ]])
  eq(got, { name = "duet://show/My doc", title = "My doc", current = true, complete = { "doc" } })
end

T["regressions 2"]["a failed update leaves the document not modifiable"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "R", content = "one" }))
    -- In an <expr> mapping text is locked (E565): setting the lines fails.
    vim.keymap.set("n", "Z", function()
      _G.res = { _G.show({ title = "R", content = "two" }) }
      return ""
    end, { expr = true })
    vim.api.nvim_feedkeys("Z", "x", false)
    return { failed = _G.res[1] == nil, modifiable = vim.bo[buf].modifiable, lines = _G.buf_info(buf).lines }
  ]])
  eq(got, { failed = true, modifiable = false, lines = { "one" } })
end

T["regressions 2"]["content buffers that leave the history are wiped, or once hidden when shown"] = function()
  local got = child.lua([[
    _G.S.max_history = 2
    local a = assert(_G.show({ title = "a", content = "a" }))
    local b = assert(_G.show({ title = "b", content = "b" }))
    -- b stays shown in a window of the user's.
    vim.cmd.split()
    vim.api.nvim_win_set_buf(0, b)
    vim.cmd.wincmd("p")
    assert(_G.show({ title = "c", content = "c" }))
    assert(_G.show({ title = "d", content = "d" }))
    local r1 = assert(_G.show({ title = "d", content = "d2", reuse = false }))
    return {
      a = vim.api.nvim_buf_is_valid(a),
      b = vim.api.nvim_buf_is_valid(b) and vim.bo[b].bufhidden,
      d_names = #vim.tbl_filter(function(x)
        return vim.api.nvim_buf_get_name(x):find("^duet://show/d") ~= nil
      end, vim.api.nvim_list_bufs()),
      r1 = vim.api.nvim_buf_get_name(r1),
    }
  ]])
  -- "d" and "d (2)" are two documents (review round 3, finding 2).
  eq(got, { a = false, b = "wipe", d_names = 2, r1 = "duet://show/d (2)" })
end

T["regressions 2"]["q in one tab keeps the file read-only in another tab's document window"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "n", path = "lua/notes.md" }))
    vim.cmd.tabnew()
    assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))
    _G.S.close()
    _G.flush()
    return { vim.bo[buf].readonly, _G.has_q(buf) }
  ]])
  eq(got, { true, true })
end

-- Review round 3 ---------------------------------------------------------------

T["regressions 3"] = MiniTest.new_set()

T["regressions 3"]["a document buffer unloaded with :bdelete is made again"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "T", content = "one" }))
    _G.S.close()
    vim.cmd.bdelete(buf)
    local again = assert(_G.show({ title = "T", content = "two" }))
    return {
      old = vim.api.nvim_buf_is_valid(buf),
      info = _G.buf_info(again),
      q = _G.has_q(again),
      name = vim.api.nvim_buf_get_name(again),
    }
  ]])
  eq(got.old, false)
  eq({ got.name, got.info.lines, got.info.buftype, got.info.bufhidden, got.info.modifiable, got.q }, {
    "duet://show/T",
    { "two" },
    "nofile",
    "hide",
    false,
    true,
  })
end

T["regressions 3"]["reuse = false keeps the earlier document: both are listed and reopen"] = function()
  local got = child.lua([[
    local a = assert(_G.show({ title = "Report", content = "one" }))
    local b = assert(_G.show({ title = "Report", content = "two", reuse = false }))
    local titles = vim.tbl_map(function(entry)
      return entry.title
    end, _G.S.list())
    local reopened = assert(_G.S.reopen("Report"))
    return { titles = titles, a = vim.api.nvim_buf_is_valid(a), reopened = reopened == a, b = b ~= a }
  ]])
  eq(got, { titles = { "Report (2)", "Report" }, a = true, reopened = true, b = true })
end

T["regressions 3"]["the document window is not a code window, a file shown there neither"] = function()
  local got = child.lua([[
    -- A second code window, current, which the document takes.
    vim.cmd.vsplit()
    local buf = assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))
    local doc = vim.api.nvim_get_current_win()
    local util = require("duet.util")
    return {
      in_doc = doc ~= _G.code and vim.api.nvim_win_get_buf(doc) == buf,
      code_window = util.code_window() == _G.code,
      last = util.last_code_window(),
      editor = require("duet.context").editor().win == _G.code,
    }
  ]])
  eq(got.in_doc, true)
  eq(got.code_window, true)
  eq(got.editor, true)
  -- The last code window is never the document's (nil: none tracked without a session).
  eq(got.last == nil or got.last == child.lua_get("_G.code"), true)
end

T["regressions 3"]["a file without write permission stays read-only once given back"] = function()
  local got = child.lua([[
    local path = _G.project .. "/lua/locked.md"
    vim.fn.writefile({ "locked" }, path)
    vim.uv.fs_chmod(path, tonumber("444", 8))
    local buf = assert(_G.show({ title = "l", path = path, focus = true }))
    _G.flush()
    -- Given back once another window shows it.
    vim.cmd.split()
    _G.wait(function()
      return not _G.has_q(buf)
    end)
    return { vim.bo[buf].readonly, _G.has_q(buf) }
  ]])
  eq(got, { true, false })
end

T["regressions 3"]["a file loaded only to be shown goes when it cannot be shown"] = function()
  child.lua([[require("duet").setup({ show = { layout = "tab" } })]])
  local got = child.lua([[
    local first = vim.api.nvim_get_current_tabpage()
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "*/notes.md",
      callback = function()
        -- Not while it loads: in the document's new tab.
        if vim.api.nvim_get_current_tabpage() ~= first then
          error("not now")
        end
      end,
    })
    local buf = _G.show({ title = "n", path = "lua/notes.md" })
    vim.api.nvim_del_autocmd(id)
    return { failed = buf == nil, loaded = vim.fn.bufloaded(_G.project .. "/lua/notes.md"), tabs = #vim.api.nvim_list_tabpages() }
  ]])
  eq(got, { failed = true, loaded = 0, tabs = 1 })
end

T["regressions 3"]["q in a file's document window does not wait for a longer mapping"] = function()
  child.lua([[
    vim.o.timeoutlen = 100000
    vim.keymap.set("n", "qz", "<Nop>")
    _G.doc = assert(_G.show({ title = "n", path = "lua/notes.md", focus = true }))
  ]])
  child.type_keys("q")
  eq(
    h.wait(function()
      return child.lua_get("#vim.fn.win_findbuf(_G.doc)") == 0
    end),
    true
  )
end

T["regressions 3"]["a document float is laid out again when the editor is resized"] = function()
  child.lua([[require("duet").setup({ show = { layout = "float", float = { width = 0.5, height = 0.5 } } })]])
  local got = child.lua([[
    assert(_G.show({ title = "Doc", content = "x" }))
    local win = vim.api.nvim_get_current_win()
    local before = vim.api.nvim_win_get_config(win).width
    vim.o.columns = 122
    vim.api.nvim_exec_autocmds("VimResized", {})
    local cfg = vim.api.nvim_win_get_config(win)
    return { before = before, after = cfg.width, col = cfg.col, title = cfg.title }
  ]])
  -- Half of the columns but the border's two.
  eq(got.after, 60)
  eq(got.after ~= got.before, true)
  eq(got.col, 30)
  eq(got.title, { { " Doc " } })
end

-- Issue #196 -----------------------------------------------------------------

-- A document window closed another way than `q` lets go of the file as `q` does.
T["closed without q"] = MiniTest.new_set({
  parametrize = {
    { ":q in the document window", "split", "lua vim.api.nvim_set_current_win(_G.doc_win); vim.cmd('quit')" },
    { "<C-w>c in the document window", "split", "lua vim.api.nvim_set_current_win(_G.doc_win); vim.cmd('close')" },
    { ":only in the code window", "split", "lua vim.api.nvim_set_current_win(_G.code); vim.cmd('only')" },
    { ":q in a document float", "float", "lua vim.api.nvim_set_current_win(_G.doc_win); vim.cmd('quit')" },
    { ":tabclose of the document tab", "tab", "lua vim.api.nvim_set_current_win(_G.doc_win); vim.cmd('tabclose')" },
  },
})

T["closed without q"]["the file duet loaded goes; shown again it is read-only with q"] = function(_, layout, close)
  child.lua(([[require("duet").setup({ show = { layout = %q } })]]):format(layout))
  child.lua([[
    -- A second code window, current, which a split document takes.
    vim.cmd.vsplit()
    _G.doc = assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    _G.doc_win = vim.fn.win_findbuf(_G.doc)[1]
  ]])
  child.cmd(close)
  local got = child.lua([[
    _G.flush()
    local gone = not vim.api.nvim_buf_is_valid(_G.doc)
    local buf = assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    local win = vim.fn.win_findbuf(buf)[1]
    return {
      gone = gone,
      readonly = vim.bo[buf].readonly,
      q = _G.has_q(buf),
      doc = _G.S.is_document_window(win),
    }
  ]])
  eq(got, { gone = true, readonly = true, q = true, doc = true })
end

T["closed without q 2"] = MiniTest.new_set()

T["closed without q 2"]["the file stays while another tab's document window shows it"] = function()
  local got = child.lua([[
    local buf = assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    local first = vim.fn.win_findbuf(buf)[1]
    vim.cmd.tabnew()
    assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    local second = vim.api.nvim_get_current_tabpage()
    vim.api.nvim_set_current_win(first)
    vim.cmd.quit()
    _G.flush()
    vim.api.nvim_set_current_tabpage(second)
    local win = vim.fn.win_findbuf(buf)[1]
    return {
      valid = vim.api.nvim_buf_is_valid(buf),
      readonly = vim.bo[buf].readonly,
      q = _G.has_q(buf),
      doc = _G.S.is_document_window(win),
    }
  ]])
  eq(got, { valid = true, readonly = true, q = true, doc = true })
end

T["closed without q 2"]["a file shown in another window too is given back, not deleted"] = function()
  local got = child.lua([[
    vim.cmd.vsplit()
    local buf = assert(_G.show({ title = "notes", path = "lua/notes.md" }))
    local doc_win = vim.fn.win_findbuf(buf)[1]
    -- The document window shows the file and the code window too: both close as the user's.
    vim.api.nvim_win_set_buf(_G.code, buf)
    _G.flush()
    vim.api.nvim_set_current_win(doc_win)
    vim.cmd.quit()
    _G.flush()
    return { valid = vim.api.nvim_buf_is_valid(buf), readonly = vim.bo[buf].readonly, q = _G.has_q(buf) }
  ]])
  eq(got, { valid = true, readonly = false, q = false })
end

T["closed without q 2"]["a content document closed with :q stays listed and reopens"] = function()
  local got = child.lua([[
    vim.cmd.vsplit()
    local buf = assert(_G.show({ title = "Summary", content = "text" }))
    vim.api.nvim_set_current_win(vim.fn.win_findbuf(buf)[1])
    vim.cmd.quit()
    _G.flush()
    local again = assert(_G.S.reopen("Summary"))
    return { same = again == buf, lines = vim.api.nvim_buf_get_lines(again, 0, -1, false) }
  ]])
  eq(got, { same = true, lines = { "text" } })
end

-- Issue #291 -------------------------------------------------------------------

-- The agent's terminal in a split on the right, focused; `_G.code` shows what the command
-- given makes of it (a start screen, an explorer, …).
local MAIN_AREA = [[
  local setup = ...
  vim.api.nvim_set_current_win(_G.code)
  vim.cmd.enew()
  vim.cmd(setup)
  _G.main = vim.api.nvim_get_current_buf()
  h.fake_agent({ script = "cat" })
  require("duet").setup({ agent = "fake" })
  _G.s = assert(require("duet.terminal").open())
  _G.term = _G.s:window()
  _G.width = vim.api.nvim_win_get_width(_G.term)
  -- The windows of the tab, left to right: "doc", "term", "main" (`_G.code`, a code
  -- window) or the filetype.
  _G.row = function()
    local out = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      out[#out + 1] = _G.S.is_document_window(win) and "doc"
        or win == _G.term and "term"
        or (win == _G.code and require("duet.util").is_code_window(win)) and "main"
        or vim.bo[buf].filetype
    end
    return out
  end
]]

T["main area"] = MiniTest.new_set()

T["main area"]["a start screen's window takes the document; q puts the start screen back"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=nofile | call setline(1, 'Welcome') | setfiletype alpha" })
  local got = child.lua([[
    local buf = assert(_G.show({ title = "Doc", content = "x" }))
    return {
      row = _G.row(),
      in_screen = vim.api.nvim_win_get_buf(_G.code) == buf,
      width = vim.api.nvim_win_get_width(_G.term) == _G.width,
      focus = vim.api.nvim_get_current_win() == _G.term,
    }
  ]])
  eq(got, { row = { "doc", "term" }, in_screen = true, width = true, focus = true })
  child.lua([[vim.api.nvim_set_current_win(_G.code)]])
  child.type_keys("q")
  eq(
    child.lua_get("{ _G.row(), vim.api.nvim_win_get_buf(_G.code) == _G.main, _G.S.is_document_window(_G.code) }"),
    { { "alpha", "term" }, true, false }
  )
end

T["main area"]["a start screen wiped when left gives an empty buffer on q"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=nofile bufhidden=wipe | setfiletype snacks_dashboard" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("{ _G.row(), vim.api.nvim_buf_is_valid(_G.main) }"), { { "doc", "term" }, false })
  child.lua([[assert(_G.S.close())]])
  eq(
    child.lua_get([[{ _G.row(), vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.code)) }]]),
    { { "main", "term" }, "" }
  )
end

T["main area"]["a start screen not in links.replace_filetypes is kept: the document splits from it"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=nofile | setfiletype alpha" })
  child.lua([[
    require("duet").setup({ agent = "fake", links = { replace_filetypes = {} } })
    assert(_G.show({ title = "Doc", content = "x" }))
  ]])
  eq(child.lua_get("_G.row()"), { "alpha", "doc", "term" })
end

T["main area"]["a modified start screen is taken as a code window and given back with its text"] = function()
  child.lua(MAIN_AREA, { "call setline(1, 'typed') | setfiletype alpha" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("_G.row()"), { "doc", "term" })
  child.lua([[assert(_G.S.close())]])
  eq(
    child.lua_get(
      "{ _G.row(), vim.api.nvim_win_get_buf(_G.code) == _G.main, vim.api.nvim_buf_get_lines(_G.main, 0, -1, false) }"
    ),
    { { "main", "term" }, true, { "typed" } }
  )
end

T["main area"]["with an explorer and the terminal, the document splits from the explorer"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=nofile winfixwidth | setfiletype neo-tree" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("{ _G.row(), vim.api.nvim_get_current_win() == _G.term }"), { { "neo-tree", "doc", "term" }, true })
end

T["main area"]["a start screen's local window options are not the document's"] = function()
  child.lua(MAIN_AREA, {
    "set number list | setlocal buftype=nofile nonumber nolist winhighlight=Normal:Error | setfiletype alpha",
  })
  local got = child.lua([[
    assert(_G.show({ title = "Doc", content = "x" }))
    return { vim.wo[_G.code].number, vim.wo[_G.code].list, vim.wo[_G.code].winhighlight, vim.wo[_G.code].wrap }
  ]])
  eq(got, { true, true, "", true })
end

T["main area"]["a quickfix list is not split from, even as the previous window"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=nofile winfixwidth | setfiletype neo-tree" })
  child.lua([[
    vim.api.nvim_set_current_win(_G.code)
    vim.cmd("botright copen")
    vim.api.nvim_set_current_win(_G.term)
    assert(_G.show({ title = "Doc", content = "x" }))
  ]])
  eq(child.lua_get("_G.row()"), { "neo-tree", "doc", "term", "qf" })
end

T["main area"]["with help and the terminal, the document goes on the side away from the terminal"] = function()
  child.lua(MAIN_AREA, { "setlocal buftype=help | setfiletype help" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("_G.row()"), { "help", "doc", "term" })
end

T["main area"]["with the terminal alone, the document goes on the side away from it"] = function()
  child.lua(MAIN_AREA, { "setfiletype text" })
  child.lua([[
    vim.api.nvim_win_close(_G.code, true)
    assert(_G.show({ title = "Doc", content = "x" }))
  ]])
  eq(child.lua_get("_G.row()"), { "doc", "term" })
end

T["main area"]["with a code window, the document takes its place; the terminal keeps its width and the focus"] = function()
  child.lua(MAIN_AREA, { "edit a.lua" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(
    child.lua_get(
      "{ _G.row(), vim.api.nvim_get_current_win() == _G.term, vim.api.nvim_win_get_width(_G.term) == _G.width }"
    ),
    { { "doc", "term" }, true, true }
  )
end

-- Issue #844 -------------------------------------------------------------------

T["code window"] = MiniTest.new_set()

T["code window"]["q with the code's buffer wiped gives its alternate buffer back"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua | setlocal bufhidden=wipe" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("{ _G.row(), vim.api.nvim_buf_is_valid(_G.main) }"), { { "doc", "term" }, false })
  child.lua([[assert(_G.S.close())]])
  eq(
    child.lua_get(
      "{ _G.row(), vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.code)), ':.') }"
    ),
    { { "main", "term" }, "lua/notes.md" }
  )
end

T["code window"]["q with the code's buffer and its alternate wiped gives an empty buffer"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua | setlocal bufhidden=wipe" })
  child.lua([[
    assert(_G.show({ title = "Doc", content = "x" }))
    vim.cmd.bwipeout(vim.fn.bufnr("lua/notes.md"))
    assert(_G.S.close())
  ]])
  eq(
    child.lua_get(
      [[{ _G.row(), vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.code)), vim.bo[vim.api.nvim_win_get_buf(_G.code)].buftype }]]
    ),
    { { "main", "term" }, "", "" }
  )
end

T["code window"]["'nohidden': the code stays loaded with its undo history, the document's window options left behind"] = function()
  child.lua(MAIN_AREA, { "set nohidden | edit a.lua | setlocal nowrap | call setline(1, 'local a = 1') | write" })
  local got = child.lua([[
    local function seq()
      return vim.api.nvim_buf_call(_G.main, function()
        return vim.fn.undotree().seq_cur
      end)
    end
    local before = seq()
    assert(_G.show({ title = "Doc", content = "x" }))
    local unloaded = not vim.api.nvim_buf_is_loaded(_G.main)
    local bufhidden = vim.bo[_G.main].bufhidden
    local doc_wrap = vim.wo[_G.code].wrap
    assert(_G.S.close())
    return {
      unloaded = unloaded,
      doc_wrap = doc_wrap,
      back = vim.api.nvim_win_get_buf(_G.code) == _G.main,
      undo = before > 0 and seq() == before,
      bufhidden = bufhidden,
      lines = vim.api.nvim_buf_get_lines(_G.main, 0, -1, false),
      wrap = vim.wo[_G.code].wrap,
      linebreak = vim.wo[_G.code].linebreak,
    }
  ]])
  eq(got, {
    unloaded = false,
    doc_wrap = true,
    back = true,
    undo = true,
    bufhidden = "",
    lines = { "local a = 1", "return a" },
    wrap = false,
    linebreak = false,
  })
end

T["code window"]["skipped for another code window"] = MiniTest.new_set({
  parametrize = {
    { "with 'winfixbuf'", "setlocal winfixbuf" },
    { "modified under 'nohidden'", "set nohidden | call setline(1, 'changed')" },
  },
})

T["code window"]["skipped for another code window"]["%s"] = function(_, pin)
  -- `_G.code` shows a.lua, pinned; the other code window, on its left, notes.md.
  child.lua(MAIN_AREA, { "edit a.lua | vsplit lua/notes.md | let g:other = win_getid() | wincmd p | " .. pin })
  local got = child.lua([[
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    local buf = assert(_G.show({ title = "Doc", content = "x" }))
    return {
      other = vim.api.nvim_win_get_buf(vim.g.other) == buf,
      code = vim.api.nvim_win_get_buf(_G.code) == _G.main,
      wins = #vim.api.nvim_tabpage_list_wins(0) - wins,
      focus = vim.api.nvim_get_current_win() == _G.term,
    }
  ]])
  eq(got, { other = true, code = true, wins = 0, focus = true })
end

T["code window"]["none to take: the document splits from the code, not right of the terminal"] = MiniTest.new_set({
  parametrize = {
    { "with 'winfixbuf'", "setlocal winfixbuf" },
    { "modified under 'nohidden'", "set nohidden | call setline(1, 'changed')" },
  },
})

T["code window"]["none to take: the document splits from the code, not right of the terminal"]["%s"] = function(_, pin)
  child.lua(MAIN_AREA, { "edit a.lua | " .. pin })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.lua_get("{ _G.row(), vim.api.nvim_get_current_win() == _G.term }"), { { "main", "doc", "term" }, true })
end

T["code window"]["a file opens in the document's window, which is then a code window; the document stays listed"] = function()
  child.lua(MAIN_AREA, { "edit a.lua" })
  local got = child.lua([[
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    assert(_G.show({ title = "n", path = "lua/notes.md" }))
    local win = assert(require("duet.open").open({ path = _G.project .. "/lua/b.lua", line = 1 }))
    _G.flush()
    return {
      win = win == _G.code,
      wins = #vim.api.nvim_tabpage_list_wins(0) - wins,
      doc_window = _G.S.is_document_window(_G.code),
      code_window = require("duet.util").is_code_window(_G.code),
      titles = vim.tbl_map(function(entry) return entry.title end, _G.S.list()),
    }
  ]])
  eq(got, { win = true, wins = 0, doc_window = false, code_window = true, titles = { "n" } })
end

T["code window"]["'autowriteall' under 'nohidden': a changed buffer is not written, the document splits"] = function()
  child.lua(MAIN_AREA, { "set nohidden autowriteall | edit a.lua | call setline(1, 'changed')" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(
    child.lua_get("{ _G.row(), vim.bo[_G.main].modified, vim.fn.readfile(_G.project .. '/a.lua')[1] }"),
    { { "main", "doc", "term" }, true, "local a = 1" }
  )
end

T["code window"]["the current code window is not taken outside Normal mode"] = MiniTest.new_set({
  parametrize = {
    { "the only code window: the document splits", "", { "main", "doc", "term" } },
    { "another code window is taken", " | vsplit lua/notes.md | wincmd p", { "doc", "main", "term" } },
  },
})

T["code window"]["the current code window is not taken outside Normal mode"]["%s"] = function(_, more, row)
  child.lua(MAIN_AREA, { "edit a.lua" .. more })
  child.lua([[vim.api.nvim_set_current_win(_G.code)]])
  child.type_keys("i")
  eq(child.api.nvim_get_mode().mode, "i")
  child.lua([[_G.doc = assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(child.api.nvim_get_mode().mode, "i")
  eq(
    child.lua_get(
      "{ _G.row(), vim.api.nvim_get_current_win() == _G.code, vim.api.nvim_win_get_buf(_G.code) == _G.main, vim.v.errmsg }"
    ),
    { row, true, true, "" }
  )
end

T["code window"]["a code window that shows the file already is not made the document's"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md" })
  child.lua([[_G.doc = assert(_G.show({ title = "n", path = "lua/notes.md" }))]])
  eq(
    child.lua_get("{ _G.row(), _G.doc == _G.main, _G.S.is_document_window(_G.code), vim.bo[_G.main].readonly }"),
    { { "main", "doc", "term" }, true, false, false }
  )
end

T["code window"]["a window in diff mode is not taken"] = function()
  child.lua(MAIN_AREA, { "edit a.lua | diffthis" })
  child.lua([[assert(_G.show({ title = "Doc", content = "x" }))]])
  eq(
    child.lua_get("{ _G.row(), vim.api.nvim_win_get_buf(_G.code) == _G.main, vim.wo[_G.code].diff }"),
    { { "main", "doc", "term" }, true, true }
  )
end

T["code window"]["a second document in the window keeps the code's alternate; q gives it back"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua" })
  local got = child.lua([[
    local function alt()
      return vim.api.nvim_win_call(_G.code, function()
        return vim.fn.bufnr("#")
      end)
    end
    local before = alt()
    local a = assert(_G.show({ title = "A", content = "a" }))
    local b = assert(_G.show({ title = "B", content = "b" }))
    local same = vim.api.nvim_win_get_buf(_G.code) == b
    assert(_G.S.close())
    local after = alt()
    return { same = same, kept = after == before, a = after == a, b = after == b }
  ]])
  eq(got, { same = true, kept = true, a = false, b = false })
end

T["code window"]["q with the code's buffer deleted (:bdelete) gives its alternate buffer back"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua" })
  child.lua([[
    assert(_G.show({ title = "Doc", content = "x" }))
    vim.cmd.bdelete(_G.main)
    assert(_G.S.close())
  ]])
  eq(
    child.lua_get(
      "{ _G.row(), vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.code)), ':.') }"
    ),
    { { "main", "term" }, "lua/notes.md" }
  )
end

T["code window"]["after q the window's alternate is what it was, never the document"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua" })
  local got = child.lua([[
    local function alt()
      return vim.api.nvim_win_call(_G.code, function()
        return vim.fn.bufnr("#")
      end)
    end
    local notes = alt()
    local named = vim.fn.bufname(notes)
    local doc = assert(_G.show({ title = "Doc", content = "x" }))
    local during = alt()
    assert(_G.S.close())
    local kept = alt()
    -- With the alternate gone, CTRL-^ has nowhere to go: not to the document.
    doc = assert(_G.show({ title = "Doc", content = "x" }))
    vim.cmd.bwipeout(notes)
    assert(_G.S.close())
    vim.api.nvim_set_current_win(_G.code)
    pcall(vim.cmd, "normal! \x1e")
    return {
      notes = named,
      during = during == notes,
      kept = kept == notes,
      gone = alt() ~= doc,
      shown = vim.api.nvim_get_current_buf() == _G.main,
    }
  ]])
  eq(got, { notes = "lua/notes.md", during = true, kept = true, gone = true, shown = true })
end

T["code window"]["the file the document window shows, opened there, is the user's again"] = function()
  child.lua(MAIN_AREA, { "edit a.lua" })
  local got = child.lua([[
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    local doc = assert(_G.show({ title = "n", path = "lua/notes.md" }))
    local win = assert(require("duet.open").open({ path = _G.project .. "/lua/notes.md", line = 2 }))
    _G.flush()
    return {
      win = win == _G.code,
      same = vim.api.nvim_win_get_buf(win) == doc,
      wins = #vim.api.nvim_tabpage_list_wins(0) - wins,
      doc_window = _G.S.is_document_window(win),
      readonly = vim.bo[doc].readonly,
      q = _G.has_q(doc),
      titles = vim.tbl_map(function(entry) return entry.title end, _G.S.list()),
    }
  ]])
  eq(got, { win = true, same = true, wins = 0, doc_window = false, readonly = false, q = false, titles = { "n" } })
end

T["code window"]["an autocommand that fails puts the code back, with its alternate buffer"] = function()
  child.lua(MAIN_AREA, { "edit lua/notes.md | edit a.lua" })
  local got = child.lua([[
    local id = vim.api.nvim_create_autocmd("BufWinEnter", {
      pattern = "duet://show/*",
      callback = function()
        error("not now")
      end,
    })
    local buf = _G.show({ title = "Doc", content = "x" })
    vim.api.nvim_del_autocmd(id)
    return {
      failed = buf == nil,
      code = vim.api.nvim_win_get_buf(_G.code) == _G.main,
      alt = vim.api.nvim_win_call(_G.code, function()
        return vim.fn.fnamemodify(vim.fn.bufname("#"), ":.")
      end),
    }
  ]])
  eq(got, { failed = true, code = true, alt = "lua/notes.md" })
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
