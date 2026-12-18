local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()
local root

-- A child in a temporary repo, with a notify recorder and helpers to start a fake agent
-- and call duet.open.open().
local function start()
  root = h.tmp_git_repo({
    ["lua/duet/init.lua"] = table.concat(
      vim.tbl_map(function(n)
        return "line " .. n
      end, vim.fn.range(1, 40)),
      "\n"
    ) .. "\n",
    ["a.lua"] = "a\n",
    ["b.lua"] = "b\n",
  })
  child.setup()
  child.o.columns, child.o.lines = 200, 50
  child.fn.chdir(root)
  child.lua([[
    _G.O = require("duet.open")
    -- Start a fake agent with `opts` given to setup(); the code window stays current.
    _G.agent = function(opts)
      h.fake_agent({ script = "cat" })
      local base = { agent = "fake", terminal = { auto_insert = false } }
      require("duet").setup(vim.tbl_deep_extend("force", base, opts or {}))
      local cur = vim.api.nvim_get_current_win()
      _G.s = assert(require("duet.terminal").open())
      vim.api.nvim_set_current_win(cur)
      vim.cmd.stopinsert() -- what focusing the terminal started with `auto_insert`
    end
    -- open() with `loc`, `from` the session when `with_from`: what it returned and where
    -- the editor is then.
    _G.open = function(loc, with_from)
      if with_from then
        loc.from = s
      end
      local win, buf, reason = O.open(loc)
      return {
        win = win,
        buf = buf,
        reason = reason,
        cur = vim.api.nvim_get_current_win(),
        name = vim.api.nvim_buf_get_name(0),
        line = vim.fn.line("."),
        col = vim.fn.col("."),
      }
    end
    -- A scratch window that is not a code window, in the current window.
    _G.scratch = function()
      vim.cmd.enew()
      vim.bo.buftype = "nofile"
      return vim.api.nvim_get_current_win()
    end
    -- The windows of the tab as winlayout() gives them, with each window named: "term"
    -- (the session's), "new" (`new`), "scratch" (`scratch_win`), else its id.
    _G.layout = function(new, scratch_win)
      local function name(node)
        if node[1] == "leaf" then
          local win = node[2]
          return win == s:window() and "term" or win == new and "new" or win == scratch_win and "scratch" or win
        end
        return { node[1], vim.tbl_map(name, node[2]) }
      end
      return name(vim.fn.winlayout())
    end
  ]])
end

local function rel(name)
  return name:sub(#root + 2)
end

local function open(loc, with_from)
  return child.lua_get("_G.open(...)", { loc, with_from or false })
end

T["open()"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

-- No duet terminal --------------------------------------------------------------

T["open()"]["with no terminal opens in the current code window"] = function()
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  local got = open({ path = root .. "/lua/duet/init.lua", line = 3, col = 4 })
  eq({ got.win, got.cur, rel(got.name), got.line, got.col }, { code, code, "lua/duet/init.lua", 3, 4 })
  eq(got.buf, child.lua_get("vim.api.nvim_win_get_buf(...)", { code }))
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["from a window that is not a code window opens in the code window"] = function()
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.cmd("botright new")
  child.lua("_G.scratch()")
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq({ got.win, got.cur, rel(got.name) }, { code, code, "a.lua" })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["from a floating window that shows a file opens in a code window under it (#142)"] = function()
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  local float = child.lua_get([[vim.api.nvim_open_win(vim.fn.bufadd("lua/duet/init.lua"), true,
    { relative = "editor", row = 5, col = 5, width = 40, height = 10 })]])
  child.cmd("edit")
  local float_buf = child.lua_get("vim.api.nvim_win_get_buf(...)", { float })
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq({ got.win, got.cur, rel(got.name) }, { code, code, "a.lua" })
  eq(child.lua_get("vim.api.nvim_win_get_buf(...)", { float }), float_buf)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["resolves a relative path"] = MiniTest.new_set({
  parametrize = {
    { "from root", { path = "duet/init.lua", root = "lua" }, false },
    { "from the tab's directory", { path = "a.lua" }, false },
    { "from the session's root", { path = "a.lua" }, true },
  },
})

T["open()"]["resolves a relative path"]["%s"] = function(_, loc, with_from)
  local want = loc.root and "lua/duet/init.lua" or loc.path
  if loc.root then
    loc.root = root .. "/" .. loc.root
  end
  child.cmd("edit b.lua")
  if with_from then
    child.lua("_G.agent()")
    -- Away from the project: only the session's root finds the file.
    child.fn.chdir(child.home)
  end
  local got = open(loc, with_from)
  eq({ got.win ~= nil, rel(got.name) }, { true, want })
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["opens a file named $NAME while NAME is set (#189)"] = MiniTest.new_set({
  parametrize = { { "relative" }, { "absolute" } },
})

T["open()"]["opens a file named $NAME while NAME is set (#189)"]["%s"] = function(kind)
  -- Expanded, the name would be a.lua, which exists.
  child.lua([[vim.fn.writefile({ "literal" }, "$DUET_T189.lua"); vim.env.DUET_T189 = "a"]])
  child.cmd("edit b.lua")
  local path = kind == "relative" and "$DUET_T189.lua" or root .. "/$DUET_T189.lua"
  local got = open({ path = path, line = 1 })
  eq({ got.win ~= nil, rel(got.name) }, { true, "$DUET_T189.lua" })
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "literal" })
  eq(child.lua_get("_G.notes"), {})
end

-- Errors ------------------------------------------------------------------------

T["open()"]["returns an error for a missing file without a notification"] = function()
  child.cmd("edit b.lua")
  local got = open({ path = "nope.lua", line = 2 })
  eq({ got.win, got.buf, rel(got.name) }, { nil, "open: no such file 'nope.lua'", "b.lua" })
  eq(child.lua_get("_G.notes"), {})
end

-- `:edit` of a FIFO would block the editor; a device is refused the same way (#615).
T["open()"]["refuses a path that is not a regular file or directory, before any window changes"] = MiniTest.new_set({
  parametrize = {
    { "a FIFO, absolute", "fifo", "absolute" },
    { "a FIFO, relative", "fifo", "relative" },
    { "a character device", "/dev/null", "absolute" },
    { "a FIFO, from a floating terminal", "fifo", "absolute", true },
  },
})

T["open()"]["refuses a path that is not a regular file or directory, before any window changes"]["%s"] = function(
  _,
  what,
  form,
  float
)
  local path = what
  if what == "fifo" then
    h.run({ "mkfifo", root .. "/pipe" })
    path = form == "relative" and "pipe" or root .. "/pipe"
  end
  child.cmd("edit b.lua")
  if float then
    child.lua([[_G.agent({ terminal = { layout = "float" } })]])
  end
  local state = [[{ wins = vim.api.nvim_tabpage_list_wins(0), cur = vim.api.nvim_get_current_win(),
    bufs = vim.api.nvim_list_bufs(), alt = vim.fn.bufnr("#") }]]
  local before = child.lua_get(state)
  local got = open({ path = path, line = 2 }, float)
  local err = ("open: cannot open '%s': not a regular file"):format(path)
  eq({ got.win, got.buf, got.reason }, { nil, err, "not a regular file" })
  eq(child.lua_get(state), before)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["opens a directory, and an absolute path to a missing file as a new buffer, as before"] = function()
  child.cmd("edit b.lua")
  child.fn.mkdir(root .. "/dir")
  local got = open({ path = root .. "/dir" })
  eq({ got.win ~= nil, vim.fs.normalize(got.name) }, { true, root .. "/dir" })
  got = open({ path = root .. "/new.lua", line = 3 })
  eq({ got.win ~= nil, rel(got.name), got.line }, { true, "new.lua", 1 })
  eq(child.lua_get("vim.fn.filereadable(...)", { root .. "/new.lua" }), 0)
end

T["open()"]["returns an error for an empty path without a notification"] = function()
  child.cmd("edit b.lua")
  local got = open({ path = "" })
  eq({ got.win, got.buf, rel(got.name) }, { nil, "open: no path", "b.lua" })
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["returns an error for a file that fails to open without a notification"] = function()
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq(got.win, nil)
  eq(vim.startswith(got.buf, ("open: cannot open '%s/a.lua': "):format(root)), true)
  eq(got.reason ~= nil and got.reason:find("cannot read", 1, true) ~= nil, true)
  eq(got.buf, ("open: cannot open '%s/a.lua': %s"):format(root, got.reason))
  -- `:edit` left the buffer before BufReadCmd failed: the window shows b.lua again (#282).
  eq(got.cur, code)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code })), "b.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua_get("_G.notes"), {})
end

-- From a session whose terminal is not the current window ------------------------

T["open()"]["hides the floating terminal of `from`"] = MiniTest.new_set({
  parametrize = { { true }, { false } },
})

T["open()"]["hides the floating terminal of `from`"]["(from given: %s)"] = function(with_from)
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua("_G.agent({ terminal = { layout = 'float' } })")
  eq(child.lua_get("{ s:is_visible(), vim.api.nvim_get_current_win() }"), { true, code })
  local got = open({ path = root .. "/a.lua", line = 1 }, with_from)
  eq({ got.win, got.cur, rel(got.name) }, { code, code, "a.lua" })
  -- Without `from`, open() does not know the float is the request's.
  eq(child.lua_get("s:is_visible()"), not with_from)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["hides the float of `from` shown in a split too (#142)"] = function()
  -- From the float: it is the window closed, not the split, the session's first window.
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua("_G.agent()")
  local split = child.lua_get("s:window()")
  local float = child.lua_get([[vim.api.nvim_open_win(s.buf, true,
    { relative = "editor", row = 5, col = 5, width = 60, height = 10 })]])
  eq(child.lua_get("s:window()"), split)
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win, got.cur, rel(got.name) }, { code, code, "a.lua" })
  eq(child.lua_get("vim.api.nvim_win_is_valid(...)", { float }), false)
  eq(child.lua_get("{ vim.api.nvim_win_is_valid(...), s:window() }", { split }), { true, split })
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["shows the float of `from` shown in a split too again when the file does not open"] = function()
  -- Session:show() would find the split and leave the float closed.
  child.cmd("edit b.lua")
  child.lua("_G.agent()")
  local split = child.lua_get("s:window()")
  child.lua([[
    vim.api.nvim_open_win(s.buf, true, { relative = "editor", row = 5, col = 5, width = 60, height = 10 })
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/a.lua",
      callback = function() error("cannot read") end,
    })
  ]])
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq(got.win, nil)
  eq(got.reason:find("cannot read", 1, true) ~= nil, true)
  local shown = child.lua_get([[vim.tbl_map(function(win)
    return { win = win, float = require("duet.util").is_float(win) }
  end, vim.fn.win_findbuf(s.buf))]])
  eq(#shown, 2)
  eq(shown[1], { win = split, float = false })
  eq(shown[2].float, true)
  eq(child.lua_get("{ vim.api.nvim_win_get_config(0).relative, vim.api.nvim_win_get_width(0) }"), { "editor", 60 })
end

T["open()"]["hides the float of another session too, which stays hidden"] = MiniTest.new_set({
  parametrize = { { "right" }, { "float" } },
})

T["open()"]["hides the float of another session too, which stays hidden"]["(the terminal of `from`: %s)"] = function(
  layout
)
  -- A side session's float over the code window: the file is not opened under it.
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua(("_G.agent({ terminal = { layout = %q } })"):format(layout))
  child.lua([[_G.side = assert(require("duet.terminal").start_side({ owner = "a test" }))]])
  eq(child.lua_get("{ s:is_visible(), side:is_visible(), vim.api.nvim_get_current_win() }"), { true, true, code })
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win, got.cur, rel(got.name) }, { code, code, "a.lua" })
  eq(child.lua_get("{ s:is_visible(), side:is_visible(), side:is_running() }"), { layout ~= "float", false, true })
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["leaves the hidden float a session starts in alone"] = function()
  -- Session:window() leaves it out: a failed open would show a terminal never shown.
  child.cmd("edit b.lua")
  child.lua("_G.agent()")
  ---The facts of a hidden float of the session, the guard's start float when `guard`.
  ---@param guard boolean
  ---@return table
  local function hidden_float(guard)
    return child.lua(
      [[
      local win = vim.api.nvim_open_win(s.buf, false,
        { relative = "editor", row = 0, col = 0, width = 20, height = 5, hide = true })
      s.exec_guard.start_float = ... and win or nil
      local facts = require("duet.open.facts")
      local got = { session = facts.window(win).session, terminal = facts.window(win).terminal,
        hides = #require("duet.open.plan").hides(facts.snapshot(s)) }
      s.exec_guard.start_float = nil
      vim.api.nvim_win_close(win, true)
      return got
    ]],
      { guard }
    )
  end
  eq(hidden_float(false), { session = true, terminal = true, hides = 1 })
  eq(hidden_float(true), { session = false, terminal = true, hides = 0 })
end

T["open()"]["without `from` hides no session's float"] = function()
  child.cmd("edit b.lua")
  child.lua("_G.agent()")
  child.lua([[_G.side = assert(require("duet.terminal").start_side({ owner = "a test" }))]])
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq(rel(got.name), "a.lua")
  eq(child.lua_get("side:is_visible()"), true)
end

T["open()"]["shows every float it hid again when the file does not open"] = MiniTest.new_set({
  parametrize = { { "the code window" }, { "the side float" }, { "the float of `from`" } },
})

T["open()"]["shows every float it hid again when the file does not open"]["(current: %s)"] = function(current)
  child.cmd("edit b.lua")
  local code = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua("_G.agent({ terminal = { layout = 'float' } })")
  child.lua([[
    _G.side = assert(require("duet.terminal").start_side({ owner = "a test" }))
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/a.lua",
      callback = function() error("cannot read") end,
    })
  ]])
  local focus = { ["the side float"] = "side", ["the float of `from`"] = "s" }
  if focus[current] then
    child.lua(("vim.api.nvim_set_current_win(%s:window())"):format(focus[current]))
    child.cmd("stopinsert")
  end
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq(got.win, nil)
  eq(got.reason:find("cannot read", 1, true) ~= nil, true)
  eq(child.lua_get("{ s:is_visible(), side:is_visible(), side:is_running() }"), { true, true, true })
  -- The window that was current, or the float shown again in its place.
  local want = focus[current] and child.lua_get(focus[current] .. ":window()") or code
  eq(got.cur, want)
  eq(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { code }):sub(-5), "b.lua")
end

T["open()"]["opens in a code window whose WinEnter enters another window once"] = function()
  -- The window is entered again, so the file and the cursor are there, and focused.
  child.cmd("edit a.lua")
  local shows = child.lua_get("vim.api.nvim_get_current_win()")
  child.cmd("botright new")
  child.lua("_G.scratch()")
  child.lua([[vim.api.nvim_create_autocmd("WinEnter", { once = true, command = "wincmd p" })]])
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq(
    { got.win, rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { shows })) },
    { shows, "a.lua" }
  )
  eq({ got.cur, got.reason }, { shows, nil })
end

T["open()"]["tries the next window when WinEnter always enters another one"] = function()
  -- A focus guard that keeps leaving the first code window: the file opens in the next.
  child.cmd("edit b.lua")
  local guarded = child.lua_get("vim.api.nvim_get_current_win()")
  child.cmd("rightbelow vsplit c.lua")
  local other = child.lua_get("vim.api.nvim_get_current_win()")
  child.cmd("botright new")
  child.lua("_G.scratch()")
  local scratch = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua(
    [[local guarded, scratch = ...
    vim.api.nvim_set_current_win(guarded)
    vim.api.nvim_set_current_win(scratch)
    vim.api.nvim_create_autocmd("WinEnter", {
      callback = function()
        if vim.api.nvim_get_current_win() == guarded then vim.cmd("wincmd p") end
      end,
    })]],
    { guarded, scratch }
  )
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq({ got.win, got.cur, rel(got.name) }, { other, other, "a.lua" })
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))", { guarded })), "b.lua")
end

T["open()"]["splits beside the split of `from` shown in a float too"] = function()
  -- The float is hidden; the split goes on the other side of the terminal's split.
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent({ terminal = { layout = 'left' } })")
  child.lua([[vim.api.nvim_open_win(s.buf, true, { relative = "editor", row = 5, col = 5, width = 60, height = 10 })]])
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win == got.cur, rel(got.name) }, { true, "a.lua" })
  eq(child.lua_get("_G.layout(...)", { got.win, scratch }), { "row", { "term", "new", "scratch" } })
end

T["open()"]["splits on the other side of the terminal of `from`"] = MiniTest.new_set({
  parametrize = {
    { "right", { "row", { "scratch", "new", "term" } } },
    { "left", { "row", { "term", "new", "scratch" } } },
    { "bottom", { "col", { "scratch", "new", "term" } } },
  },
})

T["open()"]["splits on the other side of the terminal of `from`"]["%s"] = function(layout, want)
  -- No code window: the only other window is a scratch one, which is current.
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent(...)", { { terminal = { layout = layout } } })
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win == got.cur, rel(got.name) }, { true, "a.lua" })
  eq(child.lua_get("_G.layout(...)", { got.win, scratch }), want)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["a split from the terminal of `from` does not enter it"] = function()
  -- Entering it would start Insert mode in the file with `auto_insert`.
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent(...)", { { terminal = { auto_insert = true } } })
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "n")
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win == got.cur, rel(got.name) }, { true, "a.lua" })
  eq(child.lua_get("_G.layout(...)", { got.win, scratch }), { "row", { "scratch", "new", "term" } })
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "n")
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["after a split from the terminal of `from` the previous window is the caller's"] = function()
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent()")
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win == got.cur, rel(got.name) }, { true, "a.lua" })
  eq(child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))"), scratch)
end

T["open()"]["a failure to enter the split from the terminal of `from` puts the layout back"] = function()
  -- The split is made without leaving the window open() is called from: leaving it to
  -- enter the split runs its WinLeave, which fails here.
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent()")
  child.lua(
    [[local scratch = ...
    vim.api.nvim_create_autocmd("WinLeave", {
      callback = function()
        if vim.api.nvim_get_current_win() == scratch then error("boom") end
      end,
    })]],
    { scratch }
  )
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq(got.win, nil)
  eq(got.buf:find("^open: cannot open '") ~= nil and got.reason:find("boom", 1, true) ~= nil, true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  eq(child.lua_get("_G.layout(nil, ...)", { scratch }), { "row", { "scratch", "term" } })
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["a file that fails to open after a split from the terminal of `from` does not enter it"] = function()
  -- Closing the split while it is current makes Neovim enter the window that gets its
  -- room, which can be the terminal (it starts Insert mode with `auto_insert`): here,
  -- with the terminal's width not fixed.
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent(...)", { { terminal = { auto_insert = true } } })
  child.lua([[
    local term = s:window()
    vim.wo[term].winfixwidth = false
    _G.term_enters = 0
    vim.api.nvim_create_autocmd("WinEnter", {
      callback = function()
        if vim.api.nvim_get_current_win() == term then _G.term_enters = _G.term_enters + 1 end
      end,
    })
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/a.lua",
      callback = function() error("cannot read") end,
    })
  ]])
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq({ got.win, got.cur }, { nil, scratch })
  eq(got.reason:find("cannot read", 1, true) ~= nil, true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "n")
  eq(child.lua_get("_G.term_enters"), 0)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["from a floating window splits the previous window"] = function()
  -- Three windows that are not code windows; the middle one was current before the float,
  -- and the split goes on its left. A split made in the float itself would go elsewhere
  -- (Neovim puts it to the right of the previous window here).
  local wins = child.lua_get([[(function()
    local wins = {}
    for i = 1, 3 do
      if i > 1 then vim.cmd("rightbelow vnew") end
      wins[i] = _G.scratch()
    end
    vim.api.nvim_set_current_win(wins[3])
    vim.api.nvim_set_current_win(wins[2])
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_open_win(buf, true, { relative = "editor", row = 5, col = 5, width = 30, height = 5 })
    return wins
  end)()]])
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq({ got.win == got.cur, rel(got.name) }, { true, "a.lua" })
  local layout = child.lua_get(
    [[(function(wins, new)
      local w1, w2, w3 = unpack(wins)
      local names = { [w1] = "w1", [w2] = "w2", [w3] = "w3", [new] = "new" }
      return vim.tbl_map(function(leaf)
        local win = leaf[2]
        return names[win] or win
      end, vim.fn.winlayout()[2])
    end)(...)]],
    { wins, got.win }
  )
  eq(layout, { "w1", "new", "w2", "w3" })
end

T["open()"]["without `from` splits the current window"] = function()
  local scratch = child.lua_get("_G.scratch()")
  child.lua("_G.agent()")
  local got = open({ path = root .. "/a.lua", line = 1 })
  eq(child.lua_get("_G.layout(...)", { got.win, scratch }), { "row", { "new", "scratch", "term" } })
end

T["open()"]["a failure goes back to the window open() was called from"] = MiniTest.new_set({
  parametrize = { { "right" }, { "float" } },
})

T["open()"]["a failure goes back to the window open() was called from"]["with a %s terminal"] = function(layout)
  -- The only code window fixes its buffer, so the file would open in a new split.
  child.cmd("edit b.lua")
  child.wo.winfixbuf = true
  local cur = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua("_G.agent(...)", { { terminal = { layout = layout } } })
  child.lua([[vim.api.nvim_create_autocmd("BufReadCmd", {
    pattern = "*/a.lua",
    callback = function() error("cannot read") end,
  })]])
  local before = child.lua_get("#vim.api.nvim_tabpage_list_wins(0)")
  local got = open({ path = root .. "/a.lua", line = 1 }, true)
  eq(got.win, nil)
  eq(got.reason:find("cannot read", 1, true) ~= nil, true)
  eq({ got.cur, rel(got.name) }, { cur, "b.lua" })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), before)
  -- A floating terminal hidden for the split is shown again.
  eq(child.lua_get("s:is_visible()"), true)
  eq(child.lua_get("_G.notes"), {})
end

T["open()"]["an :edit nested in an autocommand of another one leaves the outer one's alone"] = function()
  -- An autocommand while a.lua is read opens b.lua in another window, as a plugin
  -- calling duet's open from BufReadPost would.
  local got = child.lua([[
    local E = require("duet.open.edit")
    local outer = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    local other = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(outer)
    local inner
    vim.api.nvim_create_autocmd("BufReadPost", {
      pattern = "*/a.lua",
      once = true,
      callback = function()
        inner = vim.api.nvim_win_call(other, function()
          return E.edit(other, vim.fn.getcwd() .. "/b.lua")
        end)
      end,
    })
    local ok, outcome = pcall(E.edit, outer, vim.fn.getcwd() .. "/a.lua")
    return {
      outer = { ok, outcome },
      inner = inner,
      names = { vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(outer))),
        vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(other))) },
    }
  ]])
  eq(got, { outer = { true, "opened" }, inner = "opened", names = { "a.lua", "b.lua" } })
end

-- #121: the swap file's prompt of an :edit nested in an autocommand is not the outer one's.
T["open()"]["a swap file of an :edit nested in another one is not the outer one's"] = function()
  local got = child.lua([[
    local E = require("duet.open.edit")
    -- Leave a swap file for b.lua, as another Neovim would; its prompt is answered "edit".
    vim.o.directory = vim.fn.tempname() .. "//"
    vim.fn.mkdir(vim.o.directory, "p")
    vim.o.swapfile = true
    vim.o.updatecount = 200
    vim.cmd.edit("b.lua")
    vim.cmd.preserve()
    local swap = vim.fn.swapname("%")
    local copy = vim.fn.readblob(swap)
    vim.cmd("bwipeout!")
    vim.fn.writefile(copy, swap)
    vim.api.nvim_create_autocmd("SwapExists", {
      callback = function() vim.v.swapchoice = "e" end,
    })
    local outer = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    local other = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(outer)
    -- a.lua, changed, can't be left without writing it, and the write opens b.lua in the
    -- other window, then fails: the outer :edit keeps a.lua.
    vim.o.hidden = false
    vim.o.autowriteall = true
    vim.cmd.edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    local inner
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      nested = true,
      callback = function()
        vim.api.nvim_win_call(other, function()
          inner = E.edit(other, vim.fn.getcwd() .. "/b.lua")
        end)
        error("cannot write")
      end,
    })
    local outcome = E.edit(outer, vim.fn.getcwd() .. "/lua/duet/init.lua")
    return { outer = outcome, inner = inner }
  ]])
  eq(got, { outer = "kept", inner = "opened" })
end

-- #121: SwapExists gives no buffer (ev.buf is 0). Neovim fires it only while it loads a file
-- into the current buffer, so the event is fired here by hand, for another file, while the
-- current buffer is the one the outer :edit opens.
T["open()"]["a swap file of another file is not the :edit's own, whatever buffer is current"] = function()
  local got = child.lua([[
    local E = require("duet.open.edit")
    local abs = vim.fn.getcwd() .. "/lua/duet/init.lua"
    local target = vim.fn.bufadd(abs)
    vim.fn.bufload(target)
    -- a.lua, changed, can't be left without writing it, and the write fails: :edit keeps it.
    vim.o.hidden = false
    vim.o.autowriteall = true
    vim.cmd.edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        vim.api.nvim_buf_call(target, function()
          vim.api.nvim_exec_autocmds("SwapExists", { pattern = vim.fn.getcwd() .. "/b.lua" })
        end)
        error("cannot write")
      end,
    })
    return E.edit(vim.api.nvim_get_current_win(), abs)
  ]])
  eq(got, "kept")
end

return T
