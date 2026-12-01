-- Acceptance tests of the agent terminal's layouts and sizes (issue #101): where each layout
-- opens and how large, the room the code keeps in a small editor, sizes after a resize, and
-- the size of a terminal started hidden. The child's editor is 120x40, so windows have 38
-- lines (the command line and the status line take two).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

---The windows of the current tab: the duet terminal (`term`, a split or a float) and the
---code window (`code`), as `{ width, height }`; `kind` is the layout's split ("row", "col") or
---"leaf"; `index` the terminal's place in it.
---@param child table
---@return { kind: string, index?: integer, term?: integer[], code?: integer[], float?: boolean }
local function windows(child)
  local layout = e.layout(child)
  local result = { kind = layout.layout[1] }
  local leaves = result.kind == "leaf" and { layout.layout } or layout.layout[2]
  for i, leaf in ipairs(leaves) do
    local info = leaf[2]
    if info.duet then
      result.index, result.term = i, { info.width, info.height }
    else
      result.code = { info.width, info.height }
    end
  end
  for _, info in ipairs(layout.floats) do
    if info.duet then
      result.term, result.float = { info.width, info.height }, true
    end
  end
  return result
end

---Wait until the duet terminal and the code window have these widths (or heights, with
---`axis` 2). Fails the case with the windows if they don't in time.
---@param child table
---@param term integer
---@param code integer
---@param axis? integer 1 (width, default) or 2 (height)
local function wait_for_sizes(child, term, code, axis)
  axis = axis or 1
  local now
  local ok = h.wait(function()
    now = windows(child)
    return now.term ~= nil and now.code ~= nil and now.term[axis] == term and now.code[axis] == code
  end, e.TIMEOUT)
  if not ok then
    error(("sizes are %s, not %d/%d"):format(vim.inspect(now), term, code), 2)
  end
end

---The duet terminal's window config, with its border as a list of characters.
---@param child table
---@return table
local function float_config(child)
  return child.lua([[
    local s = require("duet.terminal").current()
    local cfg = vim.api.nvim_win_get_config(s:window())
    if type(cfg.border) == "table" then
      for i, part in ipairs(cfg.border) do
        cfg.border[i] = type(part) == "table" and part[1] or part
      end
    end
    return { row = cfg.row, col = cfg.col, border = cfg.border, relative = cfg.relative }
  ]])
end

---The duet terminal window's option `name`.
---@param child table
---@param name string
---@return any
local function term_option(child, name)
  return child.lua_get(
    "vim.api.nvim_get_option_value(..., { win = require('duet.terminal').current():window() })",
    { name }
  )
end

-- Criterion 3 -------------------------------------------------------------------------

local layouts, child = e.new_set()
T["layouts"] = layouts

---@type { [1]: string, [2]: table, [3]: table }[] name, terminal options, expected windows
local SPLITS = {
  { "right, default", {}, { kind = "row", index = 2, term = { 80, 38 }, code = { 39, 38 } } },
  { "left, default", { layout = "left" }, { kind = "row", index = 1, term = { 80, 38 }, code = { 39, 38 } } },
  { "bottom, default", { layout = "bottom" }, { kind = "col", index = 2, term = { 120, 15 }, code = { 120, 22 } } },
  {
    "right, a fraction",
    { split = { width = 0.5 } },
    { kind = "row", index = 2, term = { 60, 38 }, code = { 59, 38 } },
  },
  {
    "right, an absolute width",
    { split = { width = 30 } },
    { kind = "row", index = 2, term = { 30, 38 }, code = { 89, 38 } },
  },
  {
    "left, an absolute width",
    { layout = "left", split = { width = 30 } },
    { kind = "row", index = 1, term = { 30, 38 }, code = { 89, 38 } },
  },
  {
    "bottom, a fraction",
    { layout = "bottom", split = { height = 0.5 } },
    { kind = "col", index = 2, term = { 120, 19 }, code = { 120, 18 } },
  },
  {
    "bottom, an absolute height",
    { layout = "bottom", split = { height = 10 } },
    { kind = "col", index = 2, term = { 120, 10 }, code = { 120, 27 } },
  },
}

for _, case in ipairs(SPLITS) do
  local name, opts, want = case[1], case[2], case[3]
  layouts["split: " .. name] = function()
    e.setup_terminal(child, opts)
    e.cmd(child, "Duet")
    e.wait_for_event(child, "ready")
    eq(windows(child), want)
    local fixed = want.kind == "row" and "winfixwidth" or "winfixheight"
    eq(term_option(child, fixed), true)
    eq(e.notes(child), {})
  end
end

---@type { [1]: string, [2]: table, [3]: integer[], [4]: table }[] name, float options, size, config
local FLOATS = {
  { "default", {}, { 106, 32 }, { row = 2, col = 6, border = { "rounded", "╭" } } },
  { "a fraction", { width = 0.5, height = 0.5 }, { 59, 18 }, { row = 9, col = 29, border = { "rounded", "╭" } } },
  { "an absolute size", { width = 60, height = 20 }, { 60, 20 }, { row = 8, col = 29, border = { "rounded", "╭" } } },
  { "a single border", { border = "single" }, { 106, 32 }, { row = 2, col = 6, border = { "single", "┌" } } },
  { "no border", { border = "none" }, { 108, 34 }, { row = 2, col = 6 } },
}

for _, case in ipairs(FLOATS) do
  local name, opts, size, want = case[1], case[2], case[3], case[4]
  layouts["float: " .. name] = function()
    e.setup_terminal(child, { layout = "float", float = opts })
    e.cmd(child, "Duet")
    e.wait_for_event(child, "ready")
    local now = windows(child)
    eq({ now.kind, now.float, now.term, now.code }, { "leaf", true, size, { 120, 38 } })
    local cfg = float_config(child)
    eq({ cfg.relative, cfg.row, cfg.col }, { "editor", want.row, want.col })
    if want.border then
      -- The border's name, or its parts (the top-left corner first), by Neovim version.
      local shown = type(cfg.border) == "table" and cfg.border[1] or cfg.border
      eq(vim.tbl_contains(want.border, shown), true)
    elseif type(cfg.border) == "string" then
      eq(cfg.border, "none")
    else
      -- Neovim 0.11 leaves the border out for a float without one; others give empty parts.
      local parts = vim.tbl_filter(function(part)
        return part ~= ""
      end, cfg.border or {})
      eq(parts, {})
    end
    eq(e.notes(child), {})
  end
end

-- Issue #215: the room of the windows beside the split ---------------------------------

local room, room_child = e.new_set()
T["room beside the split"] = room

---The widths of the windows named in `_G.sized` of the child.
---@return integer[]
local function sized_widths()
  return room_child.lua_get("vim.tbl_map(vim.api.nvim_win_get_width, _G.sized)")
end

---Wait until the windows in `_G.sized` have `want` for widths and a duet terminal is the only
---other window, `term` columns wide. Fails the case with what they have if not in time.
---@param want integer[]
---@param term integer
local function wait_for_widths(want, term)
  local now
  local ok = h.wait(function()
    now = { sized = sized_widths(), term = windows(room_child).term }
    return vim.deep_equal(now, { sized = want, term = { term, 38 } })
  end, e.TIMEOUT)
  if not ok then
    error(("widths are %s, not %s and %d"):format(vim.inspect(now), vim.inspect(want), term), 2)
  end
end

room["switching to another project's agent keeps the shares of the code and the document"] = function()
  e.cmd(room_child, "set columns=200")
  local one = e.git_repo(room_child, "one")
  local two = e.git_repo(room_child, "two")
  e.setup_terminal(room_child, { split = { width = 80 } })
  -- The code about twice as wide as the document, then the agent of project one beside them:
  -- 118 columns left (200, the terminal's 80, two separators), 133 to 66 as before.
  e.cmd(room_child, "tcd " .. vim.fn.fnameescape(one))
  room_child.lua([[
    _G.code = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vnew")
    _G.sized = { code, vim.api.nvim_get_current_win() }
    vim.api.nvim_win_set_width(code, 133)
  ]])
  e.cmd(room_child, "Duet")
  e.wait_for_event(room_child, "ready")
  wait_for_widths({ 79, 39 }, 80)
  local first = assert(e.session(room_child))

  -- Project two's agent takes the screen (`:Duet` would hide the one shown): the first one's
  -- split closes, and the code and the document keep their shares.
  e.normal_mode(room_child)
  e.cmd(room_child, "wincmd t")
  e.cmd(room_child, "tcd " .. vim.fn.fnameescape(two))
  e.cmd(room_child, "Duet open fake")
  wait_for_widths({ 79, 39 }, 80)
  local second = assert(e.session(room_child))
  eq({ second.id ~= first.id, second.root }, { true, two })

  -- And back to project one's agent, shown again.
  e.normal_mode(room_child)
  e.cmd(room_child, "wincmd t")
  e.cmd(room_child, "tcd " .. vim.fn.fnameescape(one))
  e.cmd(room_child, "Duet open fake")
  wait_for_widths({ 79, 39 }, 80)
  eq(e.session(room_child).id, first.id)
  eq(e.notes(room_child), {})
end

room["a split opened beside a column of two rows shares its room with it"] = function()
  e.cmd(room_child, "set columns=200")
  e.setup_terminal(room_child, { split = { width = 80 } })
  -- code | col(row(a | b), row(c | d)): 66 columns for the code, 133 for the column, its
  -- windows 66 each.
  room_child.lua([[
    local code = vim.api.nvim_get_current_win()
    vim.cmd("rightbelow vnew | split | vsplit")
    local a = vim.api.nvim_get_current_win()
    vim.cmd("wincmd l")
    local b = vim.api.nvim_get_current_win()
    vim.cmd("wincmd j | vsplit")
    local c = vim.api.nvim_get_current_win()
    vim.cmd("wincmd l")
    _G.sized = { code, a, b, c, vim.api.nvim_get_current_win() }
  ]])
  eq(sized_widths(), { 66, 66, 66, 66, 66 })
  e.cmd(room_child, "Duet")
  e.wait_for_event(room_child, "ready")
  -- 118 columns left, shared 66 to 133: 39 for the code, 79 for the column, whose rows share
  -- theirs evenly.
  wait_for_widths({ 39, 39, 39, 39, 39 }, 80)
  eq(e.notes(room_child), {})
end

-- Criterion 4 -------------------------------------------------------------------------

local small, small_child = e.new_set()
T["small editor"] = small

small["an 80-column editor keeps 20 columns of code"] = function()
  e.cmd(small_child, "set columns=80")
  e.cmd(small_child, "Duet")
  e.wait_for_event(small_child, "ready")
  wait_for_sizes(small_child, 59, 20)
end

small["a 30-column editor is shared evenly"] = function()
  e.cmd(small_child, "set columns=30")
  e.cmd(small_child, "Duet")
  e.wait_for_event(small_child, "ready")
  wait_for_sizes(small_child, 14, 15)
end

small["a short editor keeps 5 lines of code below"] = function()
  e.setup_terminal(small_child, { layout = "bottom", split = { height = 30 } })
  e.cmd(small_child, "set lines=20")
  e.cmd(small_child, "Duet")
  e.wait_for_event(small_child, "ready")
  wait_for_sizes(small_child, 12, 5, 2)
end

small["a width above the cap is capped, and grows back with room"] = function()
  e.setup_terminal(small_child, { split = { width = 200 } })
  e.cmd(small_child, "Duet")
  e.wait_for_event(small_child, "ready")
  wait_for_sizes(small_child, 99, 20)
  e.cmd(small_child, "set columns=250")
  wait_for_sizes(small_child, 200, 49)
end

small["a fraction is not capped"] = function()
  e.setup_terminal(small_child, { split = { width = 0.9 } })
  e.cmd(small_child, "Duet")
  e.wait_for_event(small_child, "ready")
  wait_for_sizes(small_child, 108, 11)
end

-- Criterion 5 -------------------------------------------------------------------------

local resize, resize_child = e.new_set()
T["resize"] = resize

resize["a split resized by hand keeps its size across hide and show"] = function()
  e.cmd(resize_child, "Duet")
  e.wait_for_event(resize_child, "ready")
  e.wait_for_mode(resize_child, "t")
  e.type(resize_child, "<C-q>", ":vertical resize 50<CR>")
  wait_for_sizes(resize_child, 50, 69)
  e.cmd(resize_child, "Duet")
  eq(windows(resize_child).term, nil)
  e.cmd(resize_child, "Duet")
  wait_for_sizes(resize_child, 50, 69)
end

resize["a split resized by hand shrinks from and grows back to that size"] = function()
  e.cmd(resize_child, "Duet")
  e.wait_for_event(resize_child, "ready")
  e.wait_for_mode(resize_child, "t")
  e.type(resize_child, "<C-q>", ":vertical resize 50<CR>")
  wait_for_sizes(resize_child, 50, 69)
  e.cmd(resize_child, "set columns=100")
  wait_for_sizes(resize_child, 50, 49)
  e.cmd(resize_child, "set columns=60")
  wait_for_sizes(resize_child, 39, 20)
  e.cmd(resize_child, "set columns=120")
  wait_for_sizes(resize_child, 50, 69)
end

resize["an absolute width shrinks with the editor and grows back"] = function()
  e.cmd(resize_child, "Duet")
  e.wait_for_event(resize_child, "ready")
  wait_for_sizes(resize_child, 80, 39)
  e.cmd(resize_child, "set columns=90")
  wait_for_sizes(resize_child, 69, 20)
  e.cmd(resize_child, "set columns=200")
  wait_for_sizes(resize_child, 80, 119)
end

resize["a fraction follows the editor"] = function()
  e.setup_terminal(resize_child, { split = { width = 0.5 } })
  e.cmd(resize_child, "Duet")
  e.wait_for_event(resize_child, "ready")
  wait_for_sizes(resize_child, 60, 59)
  e.cmd(resize_child, "set columns=100")
  wait_for_sizes(resize_child, 50, 49)
end

resize["a bottom split shrinks with the editor and grows back"] = function()
  e.setup_terminal(resize_child, { layout = "bottom", split = { height = 30 } })
  e.cmd(resize_child, "Duet")
  e.wait_for_event(resize_child, "ready")
  wait_for_sizes(resize_child, 30, 7, 2)
  e.cmd(resize_child, "set lines=20")
  wait_for_sizes(resize_child, 12, 5, 2)
  e.cmd(resize_child, "set lines=40")
  wait_for_sizes(resize_child, 30, 7, 2)
end

-- Criterion 16 ------------------------------------------------------------------------

---@type { [1]: string, [2]: integer, [3]: integer }[] layout, rows, columns of its window
local HIDDEN = { { "right", 38, 80 }, { "left", 38, 80 }, { "bottom", 15, 120 }, { "float", 32, 106 } }

local hidden, hidden_child = e.new_set({ parametrize = HIDDEN })
T["started hidden"] = hidden

---The file the agent's wrapper (see setup_probe) writes its pid and pty size to.
---@param c table
---@return string
local function sizes_path(c)
  return c.home .. "/pty.sizes"
end

---Set duet up with `layout`, the fake agent started by a shell that first writes its pid and
---its pty's size (`stty size`) to sizes_path(), then runs the fake in its place (same pid).
---The shell reads the size within milliseconds of the spawn; the fake, slower to start, may
---read it only after the editor has shown the terminal and resized it.
---@param c table
---@param layout string
local function setup_probe(c, layout)
  c.lua(
    [[
    local layout, script, sizes = ...
    local probe = 'echo "$$ $(stty size)" >> "$0"; exec "$@"'
    require("duet").setup({
      agent = "fake",
      terminal = { layout = layout, close_on_exit = "never" },
      agents = { fake = { cmd = { "sh", "-c", probe, sizes, vim.v.progpath, "--clean", "-l", script } } },
    })
  ]],
    { layout, e.FAKE_AGENT, sizes_path(c) }
  )
end

---The pty size the agent `pid` was spawned with, as `{ rows, columns }` (see setup_probe).
---Fails the case if it isn't written in time.
---@param c table
---@param pid integer
---@return integer[]
local function spawn_size(c, pid)
  local size
  local ok = h.wait(function()
    local file = io.open(sizes_path(c), "rb")
    if not file then
      return false
    end
    for line in file:lines() do
      local p, rows, columns = line:match("^(%d+) (%d+) (%d+)$")
      if tonumber(p) == pid then
        size = { tonumber(rows), tonumber(columns) }
      end
    end
    file:close()
    return size ~= nil
  end, e.TIMEOUT)
  if not ok then
    error(("no pty size for the agent %d"):format(pid), 2)
  end
  return size
end

---Check the terminal's window has the size the agent started with.
---@param rows integer
---@param columns integer
local function check_shown(rows, columns)
  local now = windows(hidden_child)
  eq(now.term, { columns, rows })
end

hidden["by ensure(), the terminal is sized like its window"] = function(layout, rows, columns)
  setup_probe(hidden_child, layout)
  hidden_child.lua("require('duet.terminal').ensure()")
  local info = e.wait_for_info(hidden_child)
  eq(e.session(hidden_child).visible, false)
  eq(spawn_size(hidden_child, info.pid), { rows, columns })
  eq({ info.rows, info.columns }, { rows, columns })
  e.cmd(hidden_child, "Duet")
  check_shown(rows, columns)
end

hidden["by a send to an exited agent, the terminal is sized like its window"] = function(layout, rows, columns)
  setup_probe(hidden_child, layout)
  e.cmd(hidden_child, "Duet")
  e.wait_for_event(hidden_child, "ready")
  local first = e.wait_for_info(hidden_child).pid
  e.cmd(hidden_child, "Duet send /exit")
  e.wait_for_agent_exit(hidden_child)
  e.cmd(hidden_child, "Duet") -- hide the exited terminal, seen
  eq(e.session(hidden_child).visible, false)
  -- The send restarts the agent hidden, then shows it at once: the fake, slower to start
  -- than that, may read the shown window's size, so check the one the shell read at the
  -- spawn (see setup_probe).
  e.cmd(hidden_child, "Duet send hi")
  local info = e.wait_for_info(hidden_child, function(i)
    return i.pid ~= first
  end)
  eq(spawn_size(hidden_child, info.pid), { rows, columns })
  e.wait_for_terminal(hidden_child, "echo: hi")
  check_shown(rows, columns)
end

return T
