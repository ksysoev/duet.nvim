-- Links opened with the mouse (links/mouse.lua) and links.open(), in a child Neovim.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local lh = dofile("tests/links_helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()
local root

local function start()
  root = lh.start(child)
end

local function agent(script, opts)
  lh.agent(child, script, opts)
end

local function rel(name)
  return name:sub(#root + 2)
end

local function show_code(file, pinned)
  return lh.show_code(child, file, pinned)
end

local function require_osc8()
  lh.require_osc8(child)
end

local osc8 = lh.osc8

-- Mouse clicks -------------------------------------------------------------------

-- printf commands that turn on mouse tracking (SGR), as TUIs such as Claude Code do.
local TRACK = "printf '\\033[?1000h\\033[?1006h'; "

---Wait for `needle` in the terminal and click it with `key` (see `h.click`).
---@param needle string
---@param key? string default "<C-LeftMouse>"
---@param offset? integer cells after the start of `needle`
---@param rest? string keys sent after the press at the same place, e.g. "<C-LeftDrag>"
local function click(needle, key, offset, rest)
  h.click(child, needle, key, offset, rest)
end

-- Enter Terminal mode in the agent's terminal.
local function terminal_mode()
  child.lua("vim.api.nvim_set_current_win(s:window()); vim.cmd.startinsert()")
  eq(child.lua_get("wait(function() return vim.api.nvim_get_mode().mode == 't' end)"), true)
end

-- Wait for the click to open a file: the current buffer is no longer a terminal.
local function opened()
  eq(child.lua_get("wait(function() return vim.bo.buftype ~= 'terminal' end)"), true)
end

---The mouse reports the job read: terminal echo of SGR sequences, e.g. `^[[<0;3;1M`.
local function reports()
  return child.lua_get([[vim.iter(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false))
    :filter(function(line) return line:find("^[[<", 1, true) ~= nil end)
    :totable()]])
end

T["mouse"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["mouse"]["Ctrl+click in Terminal mode opens the file at the line"] = function()
  agent("printf 'see lua/duet/init.lua:10 now\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  terminal_mode()
  click("init.lua", nil, 3)
  opened()
  local at = child.lua_get("where()")
  eq(rel(at.name), "lua/duet/init.lua")
  eq({ at.line, at.terminal }, { 10, false })
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "n")
  eq(child.lua_get("_G.notes"), {})
end

T["mouse"]["Ctrl+click opens a link while the job tracks the mouse"] = function()
  agent(TRACK .. "printf 'plain text\\na.lua:1:1\\n'")
  terminal_mode()
  click("plain", "<LeftMouse>")
  eq(
    child.lua_get(
      "wait(function() return #vim.fn.getbufline(s.buf, 1, '$') > 0 and vim.fn.join(vim.fn.getbufline(s.buf, 1, '$')):find('[[<0;', 1, true) ~= nil end)"
    ),
    true
  )
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "t")
  click("a.lua")
  opened()
  eq({ rel(child.lua_get("where().name")), child.lua_get("where().line") }, { "a.lua", 1 })
  -- The job got the plain click only: press and release.
  eq(#reports(), 1)
  eq(reports()[1]:find("[[<16;", 1, true), nil)
end

T["mouse"]["Ctrl+click in Normal mode opens the file"] = function()
  agent("printf 'lua/duet/init.lua:12:3\\n'")
  child.lua("vim.api.nvim_set_current_win(s:window())")
  click("lua/duet")
  opened()
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line, at.col }, { "lua/duet/init.lua", 12, 3 })
end

T["mouse"]["Ctrl+click does nothing where there is no link"] = MiniTest.new_set({
  parametrize = { { "nothing here" }, { "missing/nope.lua:3" }, { "past the end" } },
})

T["mouse"]["Ctrl+click does nothing where there is no link"]["on %s"] = function(text)
  agent(TRACK .. ("printf '%s\\n'"):format(text))
  terminal_mode()
  local win = child.lua_get("vim.api.nvim_get_current_win()")
  click(text, nil, text == "past the end" and #text + 5 or 2, "<C-LeftDrag> <C-LeftRelease>")
  eq(child.lua_get("vim.api.nvim_get_current_win()"), win)
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "t")
  eq(child.lua_get("#vim.api.nvim_tabpage_list_wins(0)"), 2)
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get("vim.v.errmsg"), "")
  eq(reports(), {})
end

T["mouse"]["a Ctrl+drag on text without a link keeps Terminal mode"] = function()
  agent("printf 'nothing here\\n'")
  terminal_mode()
  click("nothing", nil, 2, "<C-LeftDrag> <C-LeftRelease>")
  eq(child.lua_get("{ vim.api.nvim_get_mode().mode, where().terminal }"), { "t", true })
end

T["mouse"]["a click kept for itself ends with its release, with or without Ctrl"] = function()
  agent(TRACK .. "printf 'nothing here\\n'")
  child.o.mousetime = 1 -- the next click is not a double-click
  terminal_mode()
  -- CTRL let go before the button: the release comes without it.
  click("nothing", nil, 2, "<C-LeftDrag> <LeftRelease>")
  eq(reports(), {})
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "t")
  -- The next plain click goes to the agent whole.
  click("here", "<LeftMouse>", 0, "<LeftRelease>")
  eq(
    child.lua_get(
      "wait(function() return vim.fn.join(vim.fn.getbufline(s.buf, 1, '$')):find('[[<0;', 1, true) ~= nil and vim.fn.join(vim.fn.getbufline(s.buf, 1, '$')):find('m', 1, true) ~= nil end)"
    ),
    true
  )
  eq(child.lua_get("vim.fn.maparg('<LeftRelease>', 't')"), "")
end

T["mouse"]["a click kept for itself is forgotten when its terminal is wiped before the release"] = function()
  agent("printf 'nothing here\\n'")
  terminal_mode()
  click("nothing", nil, 2, "<C-LeftDrag>")
  local kept = "require('duet.links.mouse').kept_buffers()"
  eq(child.lua_get(kept), { child.lua_get("s.buf") })
  child.lua("assert(s:stop())")
  eq(child.lua_get(kept), {})
end

T["mouse"]["a release mapped in terminal.keys keeps its action"] = function()
  agent("printf 'nothing here\\n'", { terminal = { keys = { ["<C-LeftRelease>"] = "hide" } } })
  terminal_mode()
  click("nothing", nil, 2, "<C-LeftRelease>")
  eq(child.lua_get("wait(function() return not s:is_visible() end)"), true)
end

T["mouse"]["Ctrl+click on the number column is not a click on the text"] = function()
  agent("printf 'a.lua:1\\n'")
  child.lua("vim.api.nvim_set_current_win(s:window()); vim.wo.number = true; vim.wo.signcolumn = 'yes'")
  click("a.lua", nil, -3)
  eq(child.lua_get("where().terminal"), true)
  eq(child.lua_get("_G.notes"), {})
end

T["mouse"]["Ctrl+click follows an OSC 8 hyperlink"] = function()
  agent(osc8("lua/duet/init.lua#L5", "Open me", "", " now"))
  child.lua("cursor_on('Open me')")
  require_osc8()
  terminal_mode()
  click("Open me", nil, 5)
  opened()
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
end

T["mouse"]["Ctrl+click hides a floating terminal"] = function()
  agent("printf 'a.lua:1\\n'", { terminal = { layout = "float" } })
  terminal_mode()
  click("a.lua")
  opened()
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("s:is_visible()"), false)
end

T["mouse"]["a link that fails to open keeps Terminal mode"] = function()
  agent("printf 'a.lua:1\n'", { terminal = { layout = "float" } })
  child.lua("s.hide = function() return nil, 'cannot hide' end")
  terminal_mode()
  click("a.lua")
  eq(child.lua_get("wait(function() return #_G.notes > 0 end)"), true)
  eq(child.lua_get("_G.notes[1].msg"), "[duet] links: cannot open 'a.lua': cannot hide")
  eq(child.lua_get("{ s:is_visible(), where().terminal }"), { true, true })
  eq(child.lua_get("wait(function() return vim.api.nvim_get_mode().mode == 't' end)"), true)
end

T["mouse"]["Ctrl+click on another window does what it does without duet"] = function()
  agent("printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  terminal_mode()
  local pos = child.lua_get("vim.fn.win_screenpos(...)", { code })
  child.api.nvim_input(("<C-LeftMouse><%d,%d>"):format(pos[2], pos[1]))
  opened()
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
end

---Click the top left of the code window with `keys` (e.g. "2<C-LeftMouse>").
---@param code integer the code window
---@param keys string
local function click_code(code, keys)
  local pos = child.lua_get("vim.fn.win_screenpos(...)", { code })
  child.api.nvim_input(("%s<%d,%d>"):format(keys, pos[2] - 1, pos[1] - 1))
end

T["mouse"]["Ctrl+click on another window runs your own mapping"] = MiniTest.new_set({
  parametrize = {
    -- { how, mode clicked in, mapping (Lua, sets _G.hit), keys, want }
    {
      "a Normal-mode callback, with the count",
      "n",
      [[vim.keymap.set("n", "<C-LeftMouse>", function()
        _G.hit = { mode = vim.api.nvim_get_mode().mode, count = vim.v.count }
      end)]],
      "2<C-LeftMouse>",
      { mode = "nt", count = 2, code = false },
    },
    {
      "a Normal-mode callback, from Terminal mode",
      "t",
      [[vim.keymap.set("n", "<C-LeftMouse>", function()
        _G.hit = { mode = vim.api.nvim_get_mode().mode, count = vim.v.count }
      end)]],
      "<C-LeftMouse>",
      { mode = "nt", count = 0, code = false },
    },
    {
      "a Terminal-mode callback",
      "t",
      [[vim.keymap.set("t", "<C-LeftMouse>", function()
        _G.hit = { mode = vim.api.nvim_get_mode().mode, count = vim.v.count }
      end)]],
      "<C-LeftMouse>",
      { mode = "t", count = 0, code = false },
    },
    {
      "keys",
      "n",
      [[vim.keymap.set("n", "<C-LeftMouse>", "<LeftMouse><Cmd>lua _G.hit = { count = vim.v.count }<CR>")]],
      "<C-LeftMouse>",
      { count = 0, code = true },
    },
    {
      "keys, with the count",
      "n",
      [[vim.keymap.set("n", "<C-LeftMouse>", "<Cmd>lua _G.hit = { count = vim.v.count }<CR>")]],
      "3<C-LeftMouse>",
      { count = 3, code = false },
    },
    {
      "keys that start with the click, remapped",
      "n",
      -- Their <C-LeftMouse> is Neovim's, not this mapping again: before 0.13, a jump to tag "foo".
      [[vim.keymap.set("n", "<C-LeftMouse>", "<C-LeftMouse><Cmd>lua _G.hit = { count = 0 }<CR>", { remap = true })]],
      "<C-LeftMouse>",
      { count = 0, code = true, name = "a.lua" },
    },
    {
      "the register",
      "n",
      [[vim.keymap.set("n", "<C-LeftMouse>", "<Cmd>lua _G.hit = { count = vim.v.count, register = vim.v.register }<CR>")]],
      '"a2<C-LeftMouse>',
      { count = 2, register = "a", code = false },
    },
    {
      "a Vimscript expression in its script",
      "n",
      [[local file = vim.fn.tempname() .. ".vim"
      vim.fn.writefile({
        "function! s:Pick() abort",
        "  return \"\\<Cmd>lua _G.hit = { count = vim.v.count }\\<CR>\"",
        "endfunction",
        "nnoremap <expr> <C-LeftMouse> <SID>Pick()",
      }, file)
      vim.cmd.source(file)]],
      "2<C-LeftMouse>",
      { count = 2, code = false },
    },
    {
      "a Vimscript expression with keys in its {rhs}",
      "n",
      [[vim.cmd("nnoremap <expr> <C-LeftMouse> v:count ? '<Cmd>lua _G.hit = { count = vim.v.count }<CR>' : ''")]],
      "4<C-LeftMouse>",
      { count = 4, code = false },
    },
    {
      "keys with <script>, which map only script-local keys",
      "n",
      [[vim.keymap.set("n", "zz", "<Cmd>lua _G.wrong = true<CR>")
      vim.cmd("nmap <script> <C-LeftMouse> <LeftMouse>zz<Cmd>lua _G.hit = { count = 0 }<CR>")]],
      "<C-LeftMouse>",
      { count = 0, code = true },
    },
    {
      "a remapped expression whose keys start with the click",
      "n",
      [[vim.cmd("nmap <expr> <C-LeftMouse> '<C-LeftMouse><Cmd>lua _G.hit = { count = 0 }<CR>'")]],
      "<C-LeftMouse>",
      { count = 0, code = true, name = "a.lua" },
    },
    {
      "Terminal-mode keys that start with the click",
      "t",
      -- Neovim's click leaves Terminal mode; the rest runs in Normal mode.
      [[vim.cmd("tmap <C-LeftMouse> <C-LeftMouse><Cmd>lua _G.hit = { mode = vim.api.nvim_get_mode().mode, count = 0 }<CR>")]],
      "<C-LeftMouse>",
      { mode = "n", count = 0, code = true, name = "a.lua" },
    },
    {
      "a mapping for all modes",
      "n",
      [[vim.cmd("map <C-LeftMouse> <Cmd>lua _G.hit = { count = 0 }<CR>")]],
      "<C-LeftMouse>",
      { count = 0, code = false },
    },
    {
      "an expression",
      "t",
      [[vim.keymap.set("n", "<C-LeftMouse>", function()
        _G.hit = { count = vim.v.count }
        return "<LeftMouse>"
      end, { expr = true })]],
      "<C-LeftMouse>",
      { count = 0, code = true },
    },
  },
})

T["mouse"]["Ctrl+click on another window runs your own mapping"]["%s"] = function(_, mode, mapping, keys, want)
  child.fn.writefile({ "foo\ta.lua\t1" }, root .. "/tags")
  agent("printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  child.api.nvim_buf_set_lines(child.api.nvim_win_get_buf(code), 0, -1, false, { "foo" })
  child.lua(mapping)
  if mode == "t" then
    terminal_mode()
  else
    child.lua("vim.api.nvim_set_current_win(s:window())")
  end
  if want.name and child.fn.has("nvim-0.13") == 1 then
    -- There Neovim's own CTRL-click toggles a multicursor instead, without changing windows.
    want = vim.tbl_extend("force", want, { code = false, name = false, mode = want.mode and "nt" })
  end
  click_code(code, keys)
  eq(child.lua_get("wait(function() return _G.hit ~= nil end)"), true)
  local hit = child.lua_get("_G.hit")
  eq({ hit.mode, hit.count, hit.register }, { want.mode, want.count, want.register })
  eq(child.lua_get("_G.wrong"), vim.NIL)
  -- The code window is current only if the mapping clicked it: <C-LeftMouse> itself
  -- would make it so.
  eq(
    child.lua(
      "local code = ...; return wait(function() return vim.api.nvim_get_current_win() == code end, 200)",
      { code }
    ),
    want.code
  )
  if want.name then
    eq(rel(child.lua_get("where().name")), want.name)
  end
  eq(child.lua_get("vim.v.errmsg"), "")
  -- duet's own mapping is back, and nothing else is left in the terminal.
  local maps = child.lua_get([[vim.api.nvim_buf_call(s.buf, function()
    return {
      vim.fn.maparg("<C-LeftMouse>", "n", false, true).desc,
      vim.fn.maparg("<C-LeftMouse>", "t", false, true).desc,
      vim.fn.maparg("<C-LeftMouse>", "x", false, true).buffer or 0,
    }
  end)]])
  eq(maps, { "duet: open the file link clicked", "duet: open the file link clicked", 0 })
end

T["mouse"]["your mapping can end waiting for a key"] = function()
  agent("printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  child.api.nvim_buf_set_lines(child.api.nvim_win_get_buf(code), 0, -1, false, { "foo" })
  child.lua([[vim.keymap.set("n", "<C-LeftMouse>", "<LeftMouse>r")]])
  child.lua("vim.api.nvim_set_current_win(s:window())")
  click_code(code, "<C-LeftMouse>")
  child.api.nvim_input("x")
  eq(
    child.lua(
      "local buf = ...; return wait(function() return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == 'xoo' end)",
      {
        child.api.nvim_win_get_buf(code),
      }
    ),
    true
  )
  eq(
    child.lua_get(
      "vim.api.nvim_buf_call(s.buf, function() return vim.fn.maparg('<C-LeftMouse>', 'n', false, true).desc end)"
    ),
    "duet: open the file link clicked"
  )
end

T["mouse"]["a double Ctrl+click on a link opens it once, until the next key"] = MiniTest.new_set({
  -- Neovim counts a fifth press as one again.
  parametrize = { { "double", 2 }, { "triple", 3 }, { "five-times", 5 } },
})

T["mouse"]["a double Ctrl+click on a link opens it once, until the next key"]["%s"] = function(_, presses)
  agent(TRACK .. "printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  local listeners = child.lua_get("vim.on_key()")
  child.lua([[local open = L.open
    L.open = function(...)
      _G.opens = (_G.opens or 0) + 1
      return open(...)
    end]])
  terminal_mode()
  local rest = { "<C-LeftRelease>" }
  for _ = 2, presses do
    vim.list_extend(rest, { "<C-LeftMouse>", "<C-LeftDrag>", "<C-LeftRelease>" })
  end
  click("a.lua", nil, 0, table.concat(rest, " "))
  opened()
  h.settle(100)
  eq(child.lua_get("{ vim.api.nvim_get_current_win(), vim.v.errmsg }"), { code, "" })
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("_G.opens"), 1)
  eq(reports(), {})
  -- The next key typed ends it.
  child.type_keys("<Esc>")
  eq(child.lua_get("vim.on_key()"), listeners)
end

T["mouse"]["a double Ctrl+click on text without a link does nothing"] = function()
  agent(TRACK .. "printf 'nothing here\\n'")
  terminal_mode()
  click("nothing", nil, 2, "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  h.settle(100)
  eq(reports(), {})
  eq(child.lua_get("{ vim.api.nvim_get_mode().mode, vim.v.errmsg }"), { "t", "" })
end

T["mouse"]["a Ctrl+click elsewhere right after a quadruple click is a new click"] = function()
  -- Neovim counts it as one, as a fifth press at the same place would be. In the window
  -- the link opened in, duet does not map it, so Neovim's own CTRL-click runs. That one
  -- must stay unmapped: duet never drops a press a mapping takes.
  child.fn.writefile({ "a\tb.lua\t1" }, root .. "/tags")
  agent("printf 'a.lua:1\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  terminal_mode()
  local rest = { "<C-LeftRelease>" }
  for _ = 2, 4 do
    vim.list_extend(rest, { "<C-LeftMouse>", "<C-LeftRelease>" })
  end
  click("a.lua", nil, 0, table.concat(rest, " "))
  opened()
  click_code(code, "<C-LeftMouse>")
  if child.fn.has("nvim-0.13") == 1 then
    -- It toggles a multicursor where you click.
    local ran = [[wait(function()
      local ns = vim.api.nvim_create_namespace("nvim.multicursor")
      return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) > 0
    end)]]
    eq(child.lua("return " .. ran), true)
  else
    -- It jumps to tag "a".
    eq(child.lua_get("wait(function() return vim.api.nvim_buf_get_name(0):find('b.lua', 1, true) ~= nil end)"), true)
  end
end

T["mouse"]["a double click mapped in terminal.keys keeps its own release"] = function()
  agent(TRACK .. "printf 'nothing here\\n'", { terminal = { keys = { ["<2-C-LeftMouse>"] = "open_link_mouse" } } })
  terminal_mode()
  click("nothing", nil, 2, "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  h.settle(100)
  eq(reports(), {})
  eq(child.lua_get("{ vim.fn.maparg('<2-C-LeftRelease>', 't'), vim.fn.maparg('<C-LeftRelease>', 't') }"), { "", "" })
  eq(child.lua_get("vim.api.nvim_get_mode().mode"), "t")
end

T["mouse"]["a Ctrl+click after a double Ctrl+click opens a link again"] = function()
  agent("printf 'a.lua:1\\nb.lua:1\\n'")
  terminal_mode()
  click("a.lua", nil, 0, "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  opened()
  child.o.mousetime = 1 -- the next click is a new one
  h.settle(20) -- longer than 'mousetime'
  terminal_mode()
  click("b.lua")
  eq(child.lua_get("wait(function() return vim.api.nvim_buf_get_name(0):find('b.lua', 1, true) ~= nil end)"), true)
end

---Record the mouse presses typed, as Neovim names them (e.g. `<C-2-LeftMouse>`), in
---`_G.presses`.
local function record_presses()
  child.lua([[_G.presses = {}
    vim.on_key(function(_, typed)
      local name = vim.fn.keytrans(typed)
      if name:find("Mouse>$") and not name:find("X1Mouse", 1, true) then
        table.insert(_G.presses, name)
      end
    end)]])
end

-- Neovim counts clicks at the same place whatever the modifiers: the issue's
-- `<LeftMouse> <LeftRelease> <C-LeftMouse> <C-LeftRelease>` is read as
-- `<LeftMouse> <LeftRelease> <C-2-LeftMouse> <C-2-LeftRelease>`.
T["mouse"]["a Ctrl+click right after plain clicks opens the link"] = MiniTest.new_set({
  parametrize = {
    { "in Terminal mode", "t", 1, "<C-2-LeftMouse>" },
    { "in Normal mode", "n", 1, "<C-2-LeftMouse>" },
    { "after two plain clicks", "t", 2, "<C-3-LeftMouse>" },
    { "after three plain clicks", "t", 3, "<C-4-LeftMouse>" },
  },
})

T["mouse"]["a Ctrl+click right after plain clicks opens the link"]["%s"] = function(_, mode, plain, want)
  agent(TRACK .. "printf 'see a.lua:1 here\\n'")
  local code = child.lua_get("vim.fn.win_getid(vim.fn.winnr('#'))")
  if mode == "t" then
    terminal_mode()
  else
    child.lua("vim.api.nvim_set_current_win(s:window())")
  end
  record_presses()
  local rest = { "<LeftRelease>" }
  for _ = 2, plain do
    vim.list_extend(rest, { "<LeftMouse>", "<LeftRelease>" })
  end
  vim.list_extend(rest, { "<C-LeftMouse>", "<C-LeftRelease>" })
  click("a.lua", "<LeftMouse>", 0, table.concat(rest, " "))
  opened()
  eq(child.lua_get("_G.presses[#_G.presses]"), want)
  eq(child.lua_get("{ vim.api.nvim_get_current_win(), vim.v.errmsg }"), { code, "" })
  eq(rel(child.lua_get("where().name")), "a.lua")
  eq(child.lua_get("_G.notes"), {})
  -- The job got the plain clicks only.
  for _, report in ipairs(reports()) do
    eq(report:find("[[<16;", 1, true), nil)
  end
end

T["mouse"]["a double Ctrl+click after a plain click acts once"] = function()
  -- The link fails to open, so the terminal stays current and gets the next press too.
  agent(TRACK .. "printf 'a.lua:1\\n'", { terminal = { layout = "float" } })
  child.lua("s.hide = function() return nil, 'cannot hide' end")
  terminal_mode()
  record_presses()
  click("a.lua", "<LeftMouse>", 0, "<LeftRelease> <C-LeftMouse> <C-LeftRelease> <C-LeftMouse> <C-LeftRelease>")
  eq(child.lua_get("wait(function() return #_G.notes > 0 end)"), true)
  h.settle(100)
  eq(child.lua_get("_G.presses"), { "<LeftMouse>", "<C-2-LeftMouse>", "<C-3-LeftMouse>" })
  eq(child.lua_get("#_G.notes"), 1)
  eq(child.lua_get("{ vim.api.nvim_get_mode().mode, vim.v.errmsg }"), { "t", "" })
  -- The job got the plain click only.
  eq(#reports(), 1)
  eq(reports()[1]:find("[[<16;", 1, true), nil)
end

T["mouse"]["a triple Ctrl+click on text without a link keeps its next presses"] = function()
  -- The next presses are <C-2-LeftMouse> and <C-3-LeftMouse>, which duet maps: they are
  -- kept, not looked at as clicks of their own.
  agent(TRACK .. "printf 'nothing here\\n'")
  terminal_mode()
  child.lua([[local at_mouse = L.at_mouse
    L.at_mouse = function(...)
      _G.looked = (_G.looked or 0) + 1
      return at_mouse(...)
    end]])
  click("nothing", nil, 2, "<C-LeftRelease> <C-LeftMouse> <C-LeftDrag> <C-LeftRelease> <C-LeftMouse> <LeftRelease>")
  h.settle(100)
  eq(child.lua_get("_G.looked"), 1)
  eq(reports(), {})
  eq(child.lua_get("{ vim.api.nvim_get_mode().mode, vim.v.errmsg }"), { "t", "" })
  -- A plain click after it goes to the job whole.
  child.o.mousetime = 1
  h.settle(20) -- longer than 'mousetime'
  click("here", "<LeftMouse>", 0, "<LeftRelease>")
  eq(
    child.lua_get(
      "wait(function() return vim.fn.join(vim.fn.getbufline(s.buf, 1, '$')):find('[[<0;', 1, true) ~= nil end)"
    ),
    true
  )
end

---The description of the terminal's own mapping of `key` in `mode`, or nil.
---@param key string
---@param mode string
---@return string|nil
local function buf_map_desc(key, mode)
  return child.lua(
    [[local key, mode = ...
    return vim.api.nvim_buf_call(s.buf, function() return vim.fn.maparg(key, mode, false, true).desc end)]],
    { key, mode }
  )
end

T["mouse"]["the double clicks of the key are mapped too"] = MiniTest.new_set({
  parametrize = {
    { "by default", {}, { "<2-C-LeftMouse>", "<3-C-LeftMouse>", "<4-C-LeftMouse>" }, {} },
    {
      "unless terminal.keys names one",
      { ["<2-C-LeftMouse>"] = false, ["<C-3-LeftMouse>"] = "hide" },
      { "<4-C-LeftMouse>" },
      { "<2-C-LeftMouse>" },
    },
    {
      "for a rebound key",
      { ["<C-LeftMouse>"] = false, ["<M-LeftMouse>"] = "open_link_mouse" },
      { "<2-M-LeftMouse>", "<3-M-LeftMouse>", "<4-M-LeftMouse>" },
      { "<2-C-LeftMouse>" },
    },
  },
})

T["mouse"]["the double clicks of the key are mapped too"]["%s"] = function(_, keys, mapped, unmapped)
  agent("printf 'a.lua:1\\n'", { terminal = { keys = keys } })
  local desc = "duet: open the file link clicked"
  for _, mode in ipairs({ "t", "n" }) do
    for _, key in ipairs(mapped) do
      eq({ key, mode, buf_map_desc(key, mode) }, { key, mode, desc })
    end
    for _, key in ipairs(unmapped) do
      eq({ key, mode, buf_map_desc(key, mode) }, { key, mode, vim.NIL })
    end
  end
end

T["mouse"]["the click can be rebound"] = function()
  agent(TRACK .. "printf 'a.lua:1\\n'", {
    terminal = { keys = { ["<C-LeftMouse>"] = false, ["<M-LeftMouse>"] = "open_link_mouse" } },
  })
  child.o.mousetime = 1 -- the second click is not a double-click
  terminal_mode()
  click("a.lua")
  -- Not mapped any more: the job gets the click, with Ctrl (16).
  eq(
    child.lua_get(
      "wait(function() return vim.fn.join(vim.fn.getbufline(s.buf, 1, '$')):find('[[<16;', 1, true) ~= nil end)"
    ),
    true
  )
  eq(child.lua_get("where().terminal"), true)
  click("a.lua", "<M-LeftMouse>")
  opened()
  eq(rel(child.lua_get("where().name")), "a.lua")
end

T["mouse"]["the click can be turned off"] = function()
  agent("printf 'a.lua:1\\n'", { terminal = { keys = { ["<C-LeftMouse>"] = false } } })
  local maps = child.lua_get([[vim.api.nvim_buf_call(s.buf, function()
    return { vim.fn.maparg("<C-LeftMouse>", "t"), vim.fn.maparg("<C-LeftMouse>", "n") }
  end)]])
  eq(maps, { "", "" })
end

-- open() -------------------------------------------------------------------------

T["open()"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["open()"]["clamps a line past the end and flashes the range"] = function()
  local info = child.lua([[
    assert(L.open({ path = "lua/duet/init.lua", line = 38, end_line = 99 }))
    local ns = vim.api.nvim_create_namespace("duet.links.flash")
    local marks = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    return { line = vim.fn.line("."), flashed = #marks > 0 }
  ]])
  eq(info, { line = 38, flashed = true })
  local cleared = child.lua_get([[wait(function()
    return #vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace("duet.links.flash"), 0, -1, {}) == 0
  end, 2000)]])
  eq(cleared, true)
end

T["open()"]["adds a jump to the jumplist"] = function()
  child.lua([[
    assert(L.open({ path = "lua/duet/init.lua", line = 5 }))
    assert(L.open({ path = "lua/duet/init.lua", line = 30 }))
  ]])
  child.type_keys("<C-o>")
  eq(child.lua_get("vim.fn.line('.')"), 5)
end

T["open()"]["adds a jump from the file the window showed"] = function()
  child.cmd("edit lua/duet/init.lua")
  child.lua("vim.api.nvim_win_set_cursor(0, { 7, 0 })")
  child.lua([[assert(L.open({ path = "a.lua", line = 1 }))]])
  child.type_keys("<C-o>")
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(0)")), "lua/duet/init.lua")
  eq(child.lua_get("vim.fn.line('.')"), 7)
end

T["open()"]["opens a hard link to the file the window shows"] = function()
  -- `:edit hard.lua` would re-edit the window's own buffer, which keeps its name.
  eq(vim.uv.fs_link(root .. "/lua/duet/init.lua", root .. "/hard.lua"), true)
  child.cmd("edit lua/duet/init.lua")
  local win = child.lua_get("vim.api.nvim_get_current_win()")
  child.lua("vim.api.nvim_win_set_cursor(0, { 7, 0 })")
  eq(child.lua_get("{ L.open({ path = 'hard.lua', line = 5 }) }"), { true })
  eq(child.lua_get("vim.api.nvim_get_current_win()"), win)
  eq(rel(child.lua_get("vim.api.nvim_buf_get_name(0)")), "lua/duet/init.lua")
  eq(child.lua_get("vim.fn.line('.')"), 5)
  child.type_keys("<C-o>")
  eq(child.lua_get("vim.fn.line('.')"), 7)
end

T["open()"]["opens a directory"] = function()
  child.fn.mkdir(root .. "/dir")
  eq(child.lua_get("L.open({ path = 'dir' })"), true)
end

T["open()"]["opens a directory whose buffer a file explorer unloads"] = function()
  child.fn.mkdir(root .. "/dir")
  local code = show_code("b.lua")
  -- As a file explorer may do: show its own buffer in place of the directory's, and
  -- unload that one.
  child.lua([[vim.api.nvim_create_autocmd("BufEnter", {
    callback = function(args)
      if vim.fn.isdirectory(args.file) == 1 then
        vim.bo[args.buf].bufhidden = "unload"
        _G.explorer = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_win_set_buf(0, _G.explorer)
        _G.unloaded = not vim.api.nvim_buf_is_loaded(args.buf)
      end
    end,
  })]])
  eq(child.lua_get("{ L.open({ path = 'dir' }) }"), { true })
  eq(child.lua_get("vim.api.nvim_get_current_win()"), code)
  eq(child.lua_get("vim.api.nvim_win_get_buf(...) == _G.explorer", { code }), true)
  eq(child.lua_get("_G.unloaded"), true)
end

T["open()"]["returns an error for a missing file"] = function()
  eq(child.lua_get("{ L.open({ path = 'nope.lua' }) }"), { vim.NIL, "links: no such file 'nope.lua'" })
end

return T
