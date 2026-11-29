-- Acceptance tests of where a file link opens (issue #104): one case per window-choice rule
-- of duet.links (see |duet-links|), each with a layout the user builds with Ex commands
-- before following a link with `gf` in the agent's terminal.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality
local h = dofile("tests/helpers.lua")

local T = MiniTest.new_set()

---Write lua/a.lua, lua/b.lua, lua/c.lua and lua/d.lua in the project, 40 numbered lines each.
---@param child table
local function write_files(child)
  for _, name in ipairs({ "a", "b", "c", "d" }) do
    e.write_file(child, "lua/" .. name .. ".lua", e.numbered(40))
  end
end

---Follow the first `needle` in the agent's terminal with `gf`, from Normal mode there.
---@param child table
---@param needle string
local function follow(child, needle)
  e.normal_mode(child)
  e.search(child, needle)
  e.type(child, "gf")
end

---The current window.
---@param child table
---@return integer
local function current(child)
  return child.api.nvim_get_current_win()
end

---The name of the buffer `win` shows, relative to the project (absolute outside it).
---@param child table
---@param win integer
---@return string
local function shown(child, win)
  return child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...)), ':.')", { win })
end

---How many windows the current tab has.
---@param child table
---@return integer
local function window_count(child)
  return #child.api.nvim_tabpage_list_wins(0)
end

---Whether `win` shows a.lua (see `write_files`) with the cursor on `line`, and is current.
---@param child table
---@param win integer
---@param line integer
local function opened_in(child, win, line)
  local at = e.where(child)
  eq({ at.win, shown(child, win), at.line }, { win, "lua/a.lua", line })
end

---The windows the user made, in tab order, by what they show.
---@param child table
---@return table<string, integer>
local function windows_by_name(child)
  local wins = {}
  for _, win in ipairs(child.api.nvim_tabpage_list_wins(0)) do
    wins[shown(child, win)] = win
  end
  return wins
end

-- Criterion 6 ------------------------------------------------------------------------

local set, child = e.new_set()
T["window choice"] = set

-- The file is already shown in a window: that window is used, though a window showing
-- another file there would be skipped for a split.
set["the window that shows the file is used"] = MiniTest.new_set({
  parametrize = { { "with 'winfixbuf'" }, { "modified, which :edit could not leave" } },
})

set["the window that shows the file is used"]["%s"] = function(kind)
  write_files(child)
  e.cmd(child, "edit lua/a.lua")
  if kind == "with 'winfixbuf'" then
    e.cmd(child, "setlocal winfixbuf")
  else
    e.cmd(child, "set nohidden")
    e.cmd(child, "call setline(1, 'changed')")
  end
  local code = current(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  opened_in(child, code, 7)
  eq(window_count(child), 2)
  if kind ~= "with 'winfixbuf'" then
    eq({ child.bo.modified, child.fn.getline(1) }, { true, "changed" })
  end
  eq(e.notes(child), {})
end

set["the previous code window is used"] = function()
  write_files(child)
  e.cmd(child, "edit lua/b.lua")
  e.cmd(child, "belowright split lua/c.lua")
  -- From the second code window: the first one in the tab is not used.
  local wins = windows_by_name(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  opened_in(child, wins["lua/c.lua"], 7)
  eq(shown(child, wins["lua/b.lua"]), "lua/b.lua")
  eq(window_count(child), 3)
end

set["without a previous code window, the first code window is used"] = function()
  write_files(child)
  e.cmd(child, "edit lua/b.lua")
  e.cmd(child, "belowright split lua/c.lua")
  -- A scratch window on the left, first in the tab, which the agent is opened from.
  e.cmd(child, "topleft vnew")
  e.cmd(child, "setlocal buftype=nofile")
  local wins = windows_by_name(child)
  local scratch = current(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  opened_in(child, wins["lua/b.lua"], 7)
  eq({ shown(child, wins["lua/c.lua"]), shown(child, scratch) }, { "lua/c.lua", "" })
  eq(window_count(child), 4)
end

set["a window with 'winfixbuf' is skipped (#52)"] = function()
  write_files(child)
  e.cmd(child, "edit lua/c.lua")
  e.cmd(child, "split lua/b.lua")
  e.cmd(child, "setlocal winfixbuf")
  -- The pinned window is the previous one, and the first in the tab.
  local wins = windows_by_name(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  opened_in(child, wins["lua/c.lua"], 7)
  eq(shown(child, wins["lua/b.lua"]), "lua/b.lua")
  eq(window_count(child), 3)
  eq(e.notes(child), {})
end

set["a window whose modified buffer cannot be left is skipped (#59)"] = function()
  write_files(child)
  e.cmd(child, "edit lua/c.lua")
  e.cmd(child, "split lua/b.lua")
  e.cmd(child, "set nohidden")
  e.cmd(child, "call setline(1, 'changed')")
  local wins = windows_by_name(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  opened_in(child, wins["lua/c.lua"], 7)
  local b = child.api.nvim_win_get_buf(wins["lua/b.lua"])
  eq(
    { shown(child, wins["lua/b.lua"]), child.api.nvim_get_option_value("modified", { buf = b }) },
    { "lua/b.lua", true }
  )
  eq(child.api.nvim_buf_get_lines(b, 0, 1, false), { "changed" })
  eq(vim.fn.readfile(child.project .. "/lua/b.lua", "", 1), { "line 1" })
  eq(window_count(child), 3)
  eq(e.notes(child), {})
end

set["a start screen"] = MiniTest.new_set({
  parametrize = { { "listed in links.replace_filetypes is replaced (#46)", true }, { "not listed is kept", false } },
})

set["a start screen"]["%s"] = function(_, listed)
  write_files(child)
  -- As a dashboard plugin draws one, in the only window.
  e.cmd(child, "setlocal buftype=nofile bufhidden=wipe")
  e.cmd(child, "call setline(1, 'Welcome')")
  e.cmd(child, "setfiletype alpha")
  local dashboard = current(child)
  e.open_agent(child, "see lua/a.lua:7 now", not listed and { links = { replace_filetypes = { "dashboard" } } } or nil)
  follow(child, "lua/a.lua")
  if listed then
    opened_in(child, dashboard, 7)
    eq(window_count(child), 2)
  else
    eq(current(child) ~= dashboard, true)
    opened_in(child, current(child), 7)
    eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(...)].filetype", { dashboard }), "alpha")
    eq(window_count(child), 3)
  end
  eq(e.notes(child), {})
end

-- { terminal.layout, the split's direction, where the code window is in it }
set["with no usable window, a split opens away from the terminal"] = MiniTest.new_set({
  parametrize = { { "right", "row", 1 }, { "left", "row", 2 }, { "bottom", "col", 1 } },
})

set["with no usable window, a split opens away from the terminal"]["with the terminal on the %s"] = function(
  layout,
  dir,
  index
)
  write_files(child)
  e.open_agent(child, "see lua/a.lua:7 now", { terminal = { layout = layout } })
  -- The terminal alone in the tab.
  e.normal_mode(child)
  e.type(child, "<C-w>o")
  eq(window_count(child), 1)
  follow(child, "lua/a.lua")
  opened_in(child, current(child), 7)
  local tree = e.layout(child).layout
  eq({ tree[1], #tree[2] }, { dir, 2 })
  local code, terminal = tree[2][index][2], tree[2][3 - index][2]
  eq({ code.current, code.duet, terminal.duet }, { true, false, true })
end

set["from a floating terminal, the float is hidden first"] = function()
  write_files(child)
  e.cmd(child, "edit lua/b.lua")
  local code = current(child)
  e.open_agent(child, "see lua/a.lua:7 now", { terminal = { layout = "float" } })
  eq(#e.layout(child).floats, 1)
  follow(child, "lua/a.lua")
  opened_in(child, code, 7)
  eq({ e.layout(child).floats, e.session(child).visible }, { {}, false })
  eq(window_count(child), 1)
end

set["when :edit fails in the chosen window, the next one is tried (#66, #83)"] = MiniTest.new_set({
  parametrize = { { "the next code window", true }, { "a split, once every code window failed", false } },
})

set["when :edit fails in the chosen window, the next one is tried (#66, #83)"]["the file opens in %s"] = function(
  _,
  free
)
  write_files(child)
  e.write_file(child, "lua/e.lua", e.numbered(40))
  ---Change the current window's buffer so that :edit can't leave it: with 'autowriteall'
  ---(set below) :edit may leave a modified buffer, but writing it fails. The cursor ends on
  ---no jump, where one from a failed :edit would be new.
  local function make_unwritable()
    e.type(child, "20G", "5G")
    e.cmd(child, "autocmd BufWriteCmd <buffer> lua error('cannot write')")
    e.cmd(child, "call setline(1, 'changed')")
  end
  e.cmd(child, "edit lua/c.lua")
  if not free then
    make_unwritable()
  end
  e.cmd(child, "split lua/d.lua")
  make_unwritable()
  -- The first window's alternate file is e.lua.
  e.cmd(child, "split lua/e.lua")
  e.cmd(child, "edit lua/b.lua")
  make_unwritable()
  e.cmd(child, "set nohidden autowriteall")
  -- b.lua (the previous window), d.lua and c.lua from the top.
  local wins = windows_by_name(child)
  local function state(win)
    return child.lua(
      [[
      return vim.api.nvim_win_call(..., function()
        return {
          buf = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":."),
          modified = vim.bo.modified,
          alt = vim.fn.fnamemodify(vim.fn.bufname("#"), ":."),
          jumps = vim.fn.getjumplist(),
          cursor = vim.api.nvim_win_get_cursor(0),
        }
      end)
    ]],
      { win }
    )
  end
  local failing = free and { "b", "d" } or { "b", "d", "c" }
  local function states()
    local all = {}
    for _, name in ipairs(failing) do
      all[name] = state(wins["lua/" .. name .. ".lua"])
    end
    return all
  end
  local before = states()
  eq({ before.b.buf, before.b.modified, before.b.alt }, { "lua/b.lua", true, "lua/e.lua" })
  eq({ before.d.buf, before.d.modified }, { "lua/d.lua", true })
  e.open_agent(child, "see lua/a.lua:7 now")
  follow(child, "lua/a.lua")
  if free then
    opened_in(child, wins["lua/c.lua"], 7)
  else
    eq(vim.tbl_contains(vim.tbl_values(wins), current(child)), false)
    opened_in(child, current(child), 7)
  end
  eq(states(), before)
  for _, name in ipairs(failing) do
    eq(vim.fn.readfile(child.project .. "/lua/" .. name .. ".lua", "", 1), { "line 1" })
  end
  eq(window_count(child), free and 4 or 5)
  eq(e.notes(child), {})
end

---`e.layout()` without the windows' sizes.
---@param layout { layout: table, floats: table[] }
---@return { layout: table, floats: table[] }
local function without_sizes(layout)
  local copy = vim.deepcopy(layout)
  local function strip(node)
    if node[1] == "leaf" then
      node[2].width, node[2].height = nil, nil
    else
      vim.tbl_map(strip, node[2])
    end
  end
  strip(copy.layout)
  return copy
end

---Follow a link whose file can only open in a new split, with a user's autocommand that
---makes the split fail. With `sidebar`, another autocommand opens a sidebar, without
---entering it, when the split is made. Returns the code window and what the tab was like
---before.
---@param sidebar? boolean
---@return integer code
---@return { layout: table, bufs: integer, win: integer, term_width: integer } before
local function fail_split(sidebar)
  write_files(child)
  -- The only code window can't be used, so the file would open in a new split.
  e.cmd(child, "edit lua/b.lua")
  e.cmd(child, "setlocal winfixbuf")
  local code = current(child)
  e.open_agent(child, "see lua/a.lua:7 now")
  e.normal_mode(child)
  e.search(child, "lua/a.lua")
  local before = {
    layout = e.layout(child),
    bufs = #child.api.nvim_list_bufs(),
    win = current(child),
    term_width = child.api.nvim_win_get_width(e.session(child).window),
  }
  e.cmd(child, [[autocmd WinLeave * lua if vim.api.nvim_win_get_config(0).relative == "" then error("boom") end]])
  if sidebar then
    child.lua([[
      vim.api.nvim_create_autocmd("WinNew", {
        once = true,
        callback = function()
          _G.sidebar = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, { split = "left", win = -1 })
          vim.api.nvim_win_set_width(_G.sidebar, 20)
        end,
      })
    ]])
  end
  e.type(child, "gf")
  return code, before
end

set["when the split fails, the layout is restored (#89)"] = MiniTest.new_set()

set["when the split fails, the layout is restored (#89)"]["with its windows, buffers and a message"] = function()
  local code, before = fail_split()
  eq(without_sizes(e.layout(child)), without_sizes(before.layout))
  eq({ #child.api.nvim_list_bufs(), current(child) }, { before.bufs, before.win })
  eq(shown(child, code), "lua/b.lua")
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].msg:find("[duet] links: cannot open 'lua/a.lua'", 1, true) ~= nil, true)
  eq(notes[1].msg:find("boom", 1, true) ~= nil, true)
end

set["when the split fails, the layout is restored (#89)"]["with the windows' sizes"] = function()
  local _, before = fail_split()
  eq(
    h.wait(function()
      return vim.deep_equal(e.layout(child), before.layout)
    end),
    true
  )
  eq(e.layout(child), before.layout)
  -- Not kept as a size set by hand (#131): shown again, the split gets the configured width.
  local width = child.api.nvim_win_get_width(e.session(child).window)
  e.cmd(child, "autocmd! WinLeave")
  e.cmd(child, "Duet toggle")
  eq(e.session(child).visible, false)
  e.cmd(child, "Duet toggle")
  eq(
    h.wait(function()
      local win = e.session(child).window
      return win ~= nil and child.api.nvim_win_get_width(win) == width
    end),
    true
  )
end

set["when the split fails, the layout is restored (#89)"]["with the terminal's size, after an autocommand opened a sidebar (#159)"] = function()
  local code, before = fail_split(true)
  local sidebar = child.lua_get("_G.sidebar")
  eq(child.api.nvim_win_is_valid(sidebar), true)
  -- The sidebar stays: only the terminal gets its width back.
  local term = e.session(child).window
  eq(child.api.nvim_win_get_width(term), before.term_width)
  -- Not squeezed: its size is not put back, it may get room the closed split left.
  eq(child.api.nvim_win_get_width(sidebar) >= 20, true)
  eq(shown(child, code), "lua/b.lua")
  -- Not kept as a size set by hand: shown again, the split gets the configured width.
  e.cmd(child, "autocmd! WinLeave")
  e.cmd(child, "Duet toggle")
  eq(e.session(child).visible, false)
  e.cmd(child, "Duet toggle")
  eq(
    h.wait(function()
      local win = e.session(child).window
      return win ~= nil and child.api.nvim_win_get_width(win) == before.term_width
    end),
    true
  )
end

set["a hard link to the file the window shows opens there (#90)"] = function()
  write_files(child)
  eq(vim.uv.fs_link(child.project .. "/lua/a.lua", child.project .. "/hard.lua"), true)
  -- 'winfixbuf': only a window showing the file itself may be used.
  e.cmd(child, "edit lua/a.lua")
  e.cmd(child, "setlocal winfixbuf")
  e.cmd(child, "20")
  local code = current(child)
  e.open_agent(child, "see hard.lua:7 now")
  follow(child, "hard.lua")
  opened_in(child, code, 7)
  eq(window_count(child), 2)
  e.type(child, "<C-o>")
  eq({ current(child), e.where(child).line }, { code, 20 })
  eq(e.notes(child), {})
end

return T
