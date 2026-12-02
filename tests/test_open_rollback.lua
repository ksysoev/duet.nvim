-- After a failed duet.open.open() the editor is as it was: one case per outcome of
-- `:edit`, comparing windows, buffers, alternate files, jumplists and the mode before and
-- after. The state is captured once per open, and a floating terminal hidden once.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()
local root

local function start()
  root = h.tmp_git_repo({ ["a.lua"] = "a\n", ["b.lua"] = "b\n", ["c.lua"] = "c\n" })
  child.setup()
  child.o.columns, child.o.lines = 200, 50
  child.fn.chdir(root)
  child.lua([[
    local function rel(buf)
      local name = vim.api.nvim_buf_get_name(buf)
      return name == "" and "" or vim.fn.fnamemodify(name, ":t")
    end
    -- What a failed open must leave as it was.
    _G.state = function()
      local function leaf(node)
        if node[1] == "leaf" then
          local win = node[2]
          local size = { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win) }
          return { win, rel(vim.api.nvim_win_get_buf(win)), size }
        end
        return { node[1], vim.tbl_map(leaf, node[2]) }
      end
      local bufs = {}
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        table.insert(bufs, { b, rel(b), vim.api.nvim_buf_is_loaded(b), vim.bo[b].buflisted })
      end
      local wins = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local alt = vim.api.nvim_win_call(win, function()
          return vim.fn.bufnr("#")
        end)
        local list, idx = unpack(vim.fn.getjumplist(win))
        local jumps = vim.tbl_map(function(jump)
          return { rel(jump.bufnr), jump.lnum }
        end, list)
        local context = vim.api.nvim_win_call(win, function()
          return vim.fn.getpos("''")
        end)
        wins[tostring(win)] = {
          alt = alt > 0 and { alt, rel(alt) } or alt,
          context = context,
          jumps = jumps,
          idx = idx,
        }
      end
      return {
        layout = leaf(vim.fn.winlayout()),
        bufs = bufs,
        wins = wins,
        mode = vim.api.nvim_get_mode().mode,
        cur = vim.api.nvim_get_current_win(),
      }
    end
    -- open() a.lua; nil, or the window when it opened.
    _G.open = function(loc)
      local win, _, reason = require("duet.open").open(vim.tbl_extend("force", { path = vim.fn.getcwd() .. "/a.lua", line = 1 }, loc or {}))
      _G.reason = reason
      return win or vim.NIL
    end
    -- A scratch window that is not a code window, in the current window.
    _G.scratch = function()
      vim.cmd.enew()
      vim.bo.buftype = "nofile"
    end
    -- Edit `file` in the current window, modified, where `:edit` can't leave it without
    -- writing it ('nohidden', 'autowriteall') and the write fails: `:edit` keeps it.
    _G.unwritable = function(file)
      vim.o.hidden = false
      vim.o.autowriteall = true
      vim.cmd.edit(file)
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
      vim.api.nvim_create_autocmd("BufWriteCmd", {
        buffer = 0,
        callback = function() error("cannot write") end,
      })
    end
    -- Reading a.lua fails, after `:edit` has left the window's buffer.
    _G.unreadable = function()
      vim.api.nvim_create_autocmd("BufReadCmd", {
        pattern = "*/a.lua",
        callback = function() error("cannot read") end,
      })
    end
    -- Leave a swap file for a.lua, as another Neovim would, and answer its ATTENTION
    -- prompt with `choice` ("a" Abort, "q" Quit).
    _G.swap_file = function(choice)
      vim.o.directory = vim.fn.tempname() .. "//"
      vim.fn.mkdir(vim.o.directory, "p")
      vim.o.swapfile = true
      vim.o.updatecount = 200
      vim.cmd.edit("a.lua")
      vim.cmd.preserve()
      local swap = vim.fn.swapname("%")
      local copy = vim.fn.readblob(swap)
      vim.cmd("bwipeout!")
      vim.fn.writefile(copy, swap)
      vim.api.nvim_create_autocmd("SwapExists", {
        callback = function() vim.v.swapchoice = choice end,
      })
    end
    -- Count the calls of `tbl[key]` in `_G.calls[name]`.
    _G.calls = {}
    _G.count = function(name, tbl, key)
      local orig = tbl[key]
      _G.calls[name] = 0
      tbl[key] = function(...)
        _G.calls[name] = _G.calls[name] + 1
        return orig(...)
      end
    end
  ]])
end

T["a failed open leaves the editor as it was"] =
  MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

local outcome_cases = {
  {
    name = "kept: in a code window, then left in the split",
    setup = [[
      vim.cmd.edit("c.lua")
      _G.unwritable("b.lua")
      _G.unreadable()
    ]],
    reason = "cannot read",
  },
  {
    name = "kept: in two code windows, then left in the split",
    setup = [[
      _G.unwritable("b.lua")
      vim.cmd("rightbelow vsplit")
      _G.unwritable("c.lua")
      _G.unreadable()
    ]],
    reason = "cannot read",
  },
  {
    name = "quit: at the swap file's prompt in a split",
    setup = [[
      _G.swap_file("q")
      vim.cmd.edit("c.lua")
      _G.scratch()
    ]],
    reason = ":edit did not open it",
  },
  {
    name = "interrupted: Abort at the swap file's prompt in a split",
    setup = [[
      _G.swap_file("a")
      vim.cmd.edit("c.lua")
      _G.scratch()
    ]],
    reason = "Keyboard interrupt",
  },
  {
    -- The split is made from the current window, of fixed width as a terminal split is.
    -- Closing it gives its room to the code window, not back to that one (#131): the
    -- sizes are put back.
    name = "failed: entering a split made from a window of fixed width",
    -- The sizes of #131, where the code window's width came back 3 columns wider.
    setup = [[
      vim.o.columns = 120
      vim.cmd.edit("b.lua")
      vim.wo.winfixbuf = true
      vim.cmd("rightbelow vnew")
      _G.scratch()
      vim.cmd("vertical resize 80")
      vim.wo.winfixwidth = true
      vim.api.nvim_create_autocmd("WinLeave", {
        callback = function() error("boom") end,
      })
    ]],
    reason = "boom",
  },
  {
    name = "left: in a split",
    setup = [[
      vim.cmd.edit("c.lua")
      _G.scratch()
      _G.unreadable()
    ]],
    reason = "cannot read",
  },
  -- #282: the code window shows its own buffer again, not an empty one for a.lua. Leaving
  -- it adds a jump, as without duet: the jumplists are left out of the comparison.
  {
    name = "left: in a code window (#282)",
    setup = [[
      vim.cmd.edit("b.lua")
      vim.cmd.edit("c.lua")
      vim.cmd("normal! m'")
      _G.unreadable()
    ]],
    reason = "cannot read",
    jump_stays = true,
  },
  {
    name = "left: in a code window, when BufReadPre fails (#282)",
    setup = [[
      vim.cmd.edit("c.lua")
      vim.api.nvim_create_autocmd("BufReadPre", {
        pattern = "*/a.lua",
        callback = function() error("boom") end,
      })
    ]],
    reason = "boom",
    jump_stays = true,
  },
  {
    name = "left: in a code window whose buffer 'nohidden' unloads (#282)",
    setup = [[
      vim.o.hidden = false
      vim.cmd.edit("c.lua")
      _G.unreadable()
    ]],
    reason = "cannot read",
    jump_stays = true,
  },
  {
    name = "left: in a start screen",
    -- Drawn, as start screens are, with c.lua as the alternate file and its context mark
    -- on another line. Leaving it adds a jump, as without duet, which no API takes out:
    -- its jumplist is left out of the comparison.
    setup = [[
      vim.cmd.edit("c.lua")
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_win_set_buf(0, buf)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "alpha", "", "menu" })
      vim.bo[buf].filetype = "alpha"
      vim.cmd("normal! 3Gm'1G")
      _G.unreadable()
    ]],
    reason = "cannot read",
    jump_stays = true,
  },
}

---`state` without the jumplists.
---@param state table
---@return table
local function without_jumps(state)
  for _, win in pairs(state.wins) do
    win.jumps, win.idx = nil, nil
  end
  return state
end

for _, case in ipairs(outcome_cases) do
  T["a failed open leaves the editor as it was"][case.name] = function()
    child.lua(case.setup)
    child.lua([[_G.count("begin", require("duet.open.txn"), "begin")]])
    local before = child.lua_get("_G.state()")
    eq(child.lua_get("_G.open()"), vim.NIL)
    eq(child.lua_get("_G.reason"):find(case.reason, 1, true) ~= nil, true)
    local after = child.lua_get("_G.state()")
    if case.jump_stays then
      before, after = without_jumps(before), without_jumps(after)
    end
    eq(after, before)
    -- Captured once, also when `:edit` failed in more than one window.
    eq(child.lua_get("_G.calls.begin"), 1)
  end
end

-- #190: open() prefers the tab's last code window, and get_context reads it.
T["a failed open leaves the editor as it was"]["and the last code window too"] = function()
  local got = child.lua([[
    local util = require("duet.util")
    util.track_code_windows(vim.api.nvim_create_augroup("test_track", {}))
    _G.swap_file("a")
    _G.unwritable("b.lua")
    local top = vim.api.nvim_get_current_win()
    vim.cmd("belowright split c.lua")
    local bottom = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(top)
    vim.cmd("belowright new")
    _G.scratch()
    -- top is tried first, as the last code window, and can't be left; bottom, entered
    -- after it, stops at the swap file's prompt.
    local entered = {}
    vim.api.nvim_create_autocmd("WinEnter", {
      callback = function()
        entered[vim.api.nvim_get_current_win()] = true
      end,
    })
    local win = _G.open()
    return {
      win = win,
      last = util.last_code_window() == top,
      entered = entered[top] and entered[bottom] and bottom ~= top,
    }
  ]])
  eq(got, { win = vim.NIL, last = true, entered = true })
end

T["a failed open leaves the editor as it was"]["and the last code window when `:edit` left one (#282)"] = function()
  local got = child.lua([[
    local util = require("duet.util")
    util.track_code_windows(vim.api.nvim_create_augroup("test_track", {}))
    vim.o.hidden = false
    vim.cmd.edit("b.lua")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    local top = vim.api.nvim_get_current_win()
    vim.cmd("belowright split c.lua")
    local bottom = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(top)
    vim.cmd("belowright new")
    _G.scratch()
    _G.unreadable()
    -- top, the last code window, can't be left; `:edit` leaves bottom's buffer, then fails:
    -- bottom shows c.lua again, and top stays the last code window.
    local win = _G.open()
    local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(bottom)), ":t")
    return { win = win, name = name, last = util.last_code_window() == top, bottom = top ~= bottom }
  ]])
  eq(got, { win = vim.NIL, name = "c.lua", last = true, bottom = true })
end

T["a failed open leaves the editor as it was"]["but never empties the window's own file when reading it fails too (#282)"] = function()
  -- 'nohidden' unloads c.lua when `:edit` leaves it; reading it again fails as reading
  -- a.lua did. The window keeps the buffer `:edit` left, and c.lua is not left loaded
  -- empty, where a write would empty the file.
  local got = child.lua([[
    vim.o.hidden = false
    vim.cmd.edit("c.lua")
    vim.api.nvim_create_autocmd("BufReadPre", {
      pattern = "*",
      callback = function() error("boom") end,
    })
    local win = _G.open()
    local c = vim.fn.bufnr(vim.fn.getcwd() .. "/c.lua")
    return {
      win = win,
      shown = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"),
      c_loaded = c ~= -1 and vim.api.nvim_buf_is_loaded(c),
      file = vim.fn.readfile("c.lua"),
    }
  ]])
  eq(got, { win = vim.NIL, shown = "a.lua", c_loaded = false, file = { "c" } })
end

T["a failed open leaves the editor as it was"]["and an empty code window `:edit` left empty (#282)"] = function()
  -- `:edit` reuses the window's empty buffer, renamed for a.lua, then fails: the window
  -- gets an empty buffer, and none is left for a.lua.
  local got = child.lua([[
    _G.unreadable()
    local win = _G.open()
    local buf = vim.api.nvim_get_current_buf()
    local names = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      table.insert(names, vim.api.nvim_buf_get_name(b))
    end
    return {
      win = win,
      name = vim.api.nvim_buf_get_name(buf),
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      names = names,
      wins = #vim.api.nvim_tabpage_list_wins(0),
    }
  ]])
  eq(got, { win = vim.NIL, name = "", lines = { "" }, names = { "" }, wins = 1 })
end

T["a failed open leaves the editor as it was"]["and records no code window before tracking starts"] = function()
  local got = child.lua([[
    vim.cmd.edit("c.lua")
    vim.cmd("belowright new")
    _G.scratch()
    _G.unreadable()
    -- `:edit` leaves c.lua's window, then fails: no session, so nothing is tracked.
    local win = _G.open()
    return { win = win, last = require("duet.util").last_code_window() or vim.NIL }
  ]])
  eq(got, { win = vim.NIL, last = vim.NIL })
end

T["a floating terminal"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["a floating terminal"]["is hidden once and shown again once across the attempts"] = function()
  child.lua([[
    _G.unwritable("b.lua")
    vim.cmd("rightbelow vsplit")
    _G.unwritable("c.lua")
    _G.unreadable()
    local cur = vim.api.nvim_get_current_win()
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { auto_insert = false, layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
    vim.api.nvim_set_current_win(cur)
    vim.cmd.stopinsert()
    _G.count("hide", s, "hide")
    _G.count("show", s, "show")
    _G.count("begin", require("duet.open.txn"), "begin")
  ]])
  local cur = child.lua_get("vim.api.nvim_get_current_win()")
  eq(child.lua_get("s:is_visible()"), true)
  eq(child.lua_get("_G.open({ from = s })"), vim.NIL)
  eq(child.lua_get("_G.reason"):find("cannot read", 1, true) ~= nil, true)
  eq(child.lua_get("_G.calls"), { begin = 1, hide = 1, show = 1 })
  eq(child.lua_get("{ s:is_visible(), vim.api.nvim_get_current_win() }"), { true, cur })
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 3)
end

T["a floating terminal"]["comes back over the code window as it was when `:edit` left it (#282)"] = function()
  child.lua([[
    vim.cmd.edit("c.lua")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_create_autocmd("BufReadPre", {
      pattern = "*/a.lua",
      callback = function() error("boom") end,
    })
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { auto_insert = false, layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
    vim.cmd.stopinsert()
  ]])
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  local term = child.lua_get("vim.api.nvim_get_current_win()")
  eq(child.lua_get("_G.open({ from = s })"), vim.NIL)
  eq(child.lua_get("_G.reason"):find("boom", 1, true) ~= nil, true)
  local got = child.lua(
    [[
    local code = ...
    local names = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b), ":t")
      if name:find("%.lua$") then
        table.insert(names, name)
      end
    end
    return {
      code = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(code)), ":t"),
      readonly = vim.bo[vim.api.nvim_win_get_buf(code)].readonly,
      names = names,
      visible = s:is_visible(),
    }
  ]],
    { code }
  )
  eq(got, { code = "c.lua", readonly = false, names = { "c.lua" }, visible = true })
  eq(child.lua_get("vim.api.nvim_get_current_win()") ~= code, true)
  eq(term ~= code, true)
end

T["a floating terminal"]["that fails to hide leaves the window open() was called from current"] = function()
  child.lua([[
    vim.cmd.edit("b.lua")
    local cur = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vsplit c.lua")
    _G.other = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(cur)
    h.fake_agent({ script = "cat" })
    require("duet").setup({ agent = "fake", terminal = { auto_insert = false, layout = "float" } })
    _G.s = assert(require("duet.terminal").open())
    vim.api.nvim_set_current_win(cur)
    vim.cmd.stopinsert()
    -- Closing it entered another window before it failed.
    s.hide = function()
      vim.api.nvim_set_current_win(_G.other)
      return nil, "cannot hide"
    end
  ]])
  local cur = child.lua_get("vim.api.nvim_get_current_win()")
  eq(child.lua_get("_G.open({ from = s })"), vim.NIL)
  eq(child.lua_get("_G.reason"), "cannot hide")
  eq(child.lua_get("vim.api.nvim_get_current_win()"), cur)
end

T["what an autocommand did meanwhile"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["what an autocommand did meanwhile"]["keeps a float it opened"] = function()
  child.lua([[
    _G.scratch()
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/a.lua",
      callback = function()
        -- A notification, say.
        local buf = vim.api.nvim_create_buf(false, true)
        _G.float = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 1, width = 10, height = 1 })
        error("cannot read")
      end,
    })
  ]])
  local layout = child.lua_get("vim.fn.winlayout()")
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.float)"), true)
  eq(child.lua_get("vim.fn.winlayout()"), layout)
end

T["what an autocommand did meanwhile"]["keeps another window's buffer it changed"] = function()
  child.lua([[
    _G.scratch()
    local cur = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vnew")
    _G.scratch()
    _G.other = vim.api.nvim_get_current_win()
    _G.other_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_win(cur)
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/a.lua",
      callback = function()
        vim.api.nvim_win_set_buf(_G.other, _G.other_buf)
        error("cannot read")
      end,
    })
  ]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("vim.api.nvim_win_get_buf(_G.other) == _G.other_buf"), true)
end

T["what an autocommand did meanwhile"]["keeps a sidebar it opened during a code window's attempt"] = function()
  -- Before the failing write: it ends the autocommands.
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        -- A sidebar (a file tree, the quickfix list), not entered.
        _G.sidebar = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, { split = "left", win = -1 })
      end,
    })
    _G.unwritable("b.lua")
  ]])
  -- `:edit` keeps b.lua, then the file opens in a split.
  eq(child.lua_get("_G.open() ~= vim.NIL"), true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.sidebar)"), true)
end

T["what an autocommand did meanwhile"]["keeps an empty buffer it made before a split failed"] = function()
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        _G.made = vim.api.nvim_create_buf(false, true)
      end,
    })
    _G.unwritable("b.lua")
    _G.no_split = true
    -- The split fails, as nvim_open_win() does without room (E36).
    local open_win = vim.api.nvim_open_win
    vim.api.nvim_open_win = function(buf, enter, config)
      if _G.no_split and config.split then error("no split") end
      return open_win(buf, enter, config)
    end
  ]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("_G.reason"):find("no split", 1, true) ~= nil, true)
  eq(child.lua_get("vim.api.nvim_buf_is_valid(_G.made)"), true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
end

T["what an autocommand did meanwhile"]["skips a code window it closed"] = function()
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        vim.api.nvim_win_close(_G.second, true)
      end,
    })
    _G.unwritable("b.lua")
    local first = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vsplit")
    _G.unwritable("c.lua")
    _G.second = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(first)
  ]])
  -- The next window planned is gone: the file opens in a split.
  local win = child.lua_get("_G.open()")
  eq(win ~= vim.NIL, true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.second)"), false)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "a.lua")
end

T["what an autocommand did meanwhile"]["keeps a sidebar an earlier attempt opened when the split fails"] = function()
  -- Before the failing write: it ends the autocommands.
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        _G.sidebar = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, { split = "left", win = -1 })
        _G.no_split = true
      end,
    })
    _G.unwritable("b.lua")
    -- The split fails, as nvim_open_win() does without room (E36).
    local open_win = vim.api.nvim_open_win
    vim.api.nvim_open_win = function(buf, enter, config)
      if _G.no_split and config.split then error("no split") end
      return open_win(buf, enter, config)
    end
  ]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("_G.reason"):find("no split", 1, true) ~= nil, true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.sidebar)"), true)
end

T["what an autocommand did meanwhile"]["splits another window when it closed the one planned"] = function()
  child.lua([[
    _G.scratch()
    _G.planned = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vnew")
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        vim.api.nvim_win_close(_G.planned, true)
      end,
    })
    _G.unwritable("b.lua")
    vim.api.nvim_set_current_win(_G.planned)
  ]])
  -- The split was planned from the scratch window, which is current.
  eq(child.lua_get("_G.open() ~= vim.NIL"), true)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["what an autocommand did meanwhile"]["splits when it closed the start screen"] = function()
  child.lua([[
    vim.cmd("botright new")
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(0, buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "alpha" })
    vim.bo[buf].filetype = "alpha"
    _G.screen = vim.api.nvim_get_current_win()
    vim.cmd.wincmd("p")
    vim.cmd.edit("b.lua")
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = 0,
      callback = function()
        vim.api.nvim_win_close(_G.screen, true)
      end,
    })
    _G.unwritable("b.lua")
  ]])
  eq(child.lua_get("_G.open() ~= vim.NIL"), true)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["what an autocommand did meanwhile"]["is not taken for the split when it entered another window"] = function()
  child.lua([[
    _G.scratch()
    _G.user = vim.api.nvim_get_current_win()
    _G.unreadable()
  ]])
  local layout = child.lua_get("vim.fn.winlayout()")
  -- Each time: the split is entered twice, then given up.
  child.lua([[vim.api.nvim_create_autocmd("WinEnter", {
    callback = function()
      if vim.api.nvim_get_current_win() ~= _G.user then vim.cmd("wincmd p") end
    end,
  })]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("_G.reason"), "an autocommand left the window")
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.user)"), true)
  eq(child.lua_get("vim.fn.winlayout()"), layout)
end

T["what an autocommand did meanwhile"]["does not fail the split when it errors in WinNew"] = function()
  -- nvim_open_win() reports an autocommand's error without failing: the split is made, and
  -- the file opens there. A split that fails is one nvim_open_win() refuses (see above).
  child.lua([[
    _G.scratch()
    vim.api.nvim_create_autocmd("WinNew", { once = true, callback = function() error("in WinNew") end })
  ]])
  local win = child.lua_get("_G.open()")
  eq(win ~= vim.NIL, true)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "a.lua")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["what an autocommand did meanwhile"]["keeps a window it opened and entered during the split (#142)"] = function()
  -- The split is the window nvim_open_win() gives, not the one current after it: the
  -- rollback closes the split and keeps the sidebar and its buffer.
  child.lua([[
    _G.scratch()
    _G.user = vim.api.nvim_get_current_win()
    _G.unreadable()
    vim.api.nvim_create_autocmd("WinNew", {
      once = true,
      callback = function()
        _G.sidebar_buf = vim.api.nvim_create_buf(false, false)
        _G.sidebar = vim.api.nvim_open_win(_G.sidebar_buf, true, { split = "right", win = _G.user })
      end,
    })
  ]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("_G.reason"):find("cannot read", 1, true) ~= nil, true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.sidebar)"), true)
  eq(child.lua_get("vim.api.nvim_buf_is_valid(_G.sidebar_buf)"), true)
  eq(child.lua_get("vim.api.nvim_win_get_buf(_G.sidebar) == _G.sidebar_buf"), true)
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.user)"), true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
end

T["what an autocommand did meanwhile"]["closed the window during :edit: an error, not an exception (#192)"] = function()
  -- A code file in a vsplit: `:edit` reads a.lua there, and BufReadPost closes the window.
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.cmd("rightbelow vsplit")
    _G.target = vim.api.nvim_get_current_win()
    vim.api.nvim_create_autocmd("BufReadPost", { once = true, command = "close" })
  ]])
  local ok, win = pcall(child.lua_get, "_G.open()")
  eq(ok, true)
  eq(win, vim.NIL)
  eq(child.lua_get("_G.reason"), "an autocommand closed the window")
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.target)"), false)
  -- No buffer for a.lua is left behind, and the window that is left shows b.lua.
  eq(child.lua_get("vim.fn.bufnr(vim.fn.getcwd() .. '/a.lua')"), -1)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t')"), "b.lua")
end

T["what an autocommand did meanwhile"]["closed the split during :edit: an error, not an exception (#192)"] = function()
  child.lua([[
    _G.scratch()
    _G.user = vim.api.nvim_get_current_win()
    vim.api.nvim_create_autocmd("BufReadPost", { once = true, command = "close" })
  ]])
  local ok, win = pcall(child.lua_get, "_G.open()")
  eq(ok, true)
  eq(win, vim.NIL)
  eq(child.lua_get("_G.reason"), "an autocommand closed the window")
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.user"), true)
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua_get("vim.fn.bufnr(vim.fn.getcwd() .. '/a.lua')"), -1)
end

T["what an autocommand did meanwhile"]["closed the window during :edit: no other window is tried (#192)"] = function()
  -- Two code windows where `:edit` could open a.lua: the first one planned is closed, and
  -- the open ends there, without trying the other one or a split.
  child.lua([[
    vim.cmd.edit("b.lua")
    _G.other = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vsplit")
    vim.cmd.edit("c.lua")
    vim.api.nvim_create_autocmd("BufReadPost", { once = true, command = "close" })
  ]])
  eq(child.lua_get("_G.open()"), vim.NIL)
  eq(child.lua_get("_G.reason"), "an autocommand closed the window")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 1)
  eq(child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.other)), ':t')"), "b.lua")
  eq(child.lua_get("vim.fn.bufnr(vim.fn.getcwd() .. '/a.lua')"), -1)
end

T["what an autocommand did meanwhile"]["closed the window during :edit and failed: its error is kept (#192)"] = function()
  child.lua([[
    vim.cmd.edit("b.lua")
    vim.cmd("rightbelow vsplit")
    vim.api.nvim_create_autocmd("BufReadPost", {
      once = true,
      callback = function()
        vim.cmd.close()
        error("after close")
      end,
    })
  ]])
  local err = child.lua_get([[select(2, require("duet.open").open({ path = vim.fn.getcwd() .. "/a.lua", line = 1 }))]])
  -- The one line shows the autocommand's error (util.error_line()); the log has the rest.
  eq(vim.startswith(err, "open: cannot open '"), true)
  eq(err:find("after close", 1, true) ~= nil, true)
end

return T
