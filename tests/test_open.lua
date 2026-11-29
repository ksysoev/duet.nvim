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

-- Errors ------------------------------------------------------------------------

T["open()"]["returns an error for a missing file without a notification"] = function()
  child.cmd("edit b.lua")
  local got = open({ path = "nope.lua", line = 2 })
  eq({ got.win, got.buf, rel(got.name) }, { nil, "open: no such file 'nope.lua'", "b.lua" })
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
  -- `:edit` left the buffer before BufReadCmd failed, as without duet: the window stays.
  eq(got.cur, code)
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

return T
