-- Integration tests of duet.open.open() in a document's window (duet.show's "split" layout, issue
-- #847): where CTRL-^ and CTRL-O lead after a file opened over the document, from outside its
-- window and from inside it, and what a failed open leaves, in a child Neovim.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: alt.lua, then main.lua (the cursor on line 20, column 3) edited in `_G.code`,
-- with a scratch window beside it, the current one, as the agent's terminal is.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  for _, name in ipairs({ "alt", "main", "other", "shown" }) do
    local lines = vim.tbl_map(function(n)
      return name .. " " .. n
    end, vim.fn.range(1, 60))
    vim.fn.writefile(lines, name .. ".lua")
  end
  _G.S = require("duet.show")
  _G.code = vim.api.nvim_get_current_win()
  vim.cmd("botright vnew")
  vim.bo.buftype = "nofile"
  _G.outside = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(_G.code)
  vim.cmd.edit("alt.lua")
  vim.cmd.edit("main.lua")
  vim.api.nvim_win_set_cursor(0, { 20, 3 })
  _G.main = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_current_win(_G.outside)

  local function name(buf)
    return buf > 0 and vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t") or ""
  end
  -- Show the content document Doc.
  _G.doc = function(opts)
    assert(_G.S.show(vim.tbl_extend("force", { title = "Doc", content = "one\ntwo\nthree" }, opts or {})))
    assert(_G.S.is_document_window(_G.code))
  end
  _G.open = function(path, line)
    local win, err = require("duet.open").open({ path = vim.fn.getcwd() .. "/" .. path, line = line })
    return win == _G.code or err
  end
  -- The document's window: what it shows, its alternate file and its jumps, oldest first.
  _G.state = function()
    return vim.api.nvim_win_call(_G.code, function()
      local list, idx = unpack(vim.fn.getjumplist())
      local jumps = vim.tbl_map(function(jump)
        return ("%s:%d:%d"):format(name(jump.bufnr), jump.lnum, jump.col)
      end, list)
      return {
        name = name(vim.api.nvim_get_current_buf()),
        cursor = vim.api.nvim_win_get_cursor(0),
        alt = name(vim.fn.bufnr("#")),
        jumps = jumps,
        idx = idx,
      }
    end)
  end
  -- Press `key` in the document's window; what it shows then, and its cursor.
  _G.press = function(key)
    vim.api.nvim_set_current_win(_G.code)
    pcall(vim.cmd, "normal! " .. vim.keycode(key))
    local now = _G.state()
    return { now.name, now.cursor[1], now.cursor[2] }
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

---The state of the document's window (see PRELUDE).
---@return table
local function state()
  return child.lua_get("_G.state()")
end

---Whether a jump of `now` is in the document or the file `name`.
---@param now table
---@param name string
---@return boolean
local function has_jump(now, name)
  return vim.iter(now.jumps):any(function(jump)
    return vim.startswith(jump, name .. ":")
  end)
end

T["from outside"] = MiniTest.new_set()

T["from outside"]["with %s, CTRL-^ and CTRL-O lead to the code it hid"] = MiniTest.new_set({
  parametrize = {
    { "a content document", {}, "Doc" },
    { "a shown file", { path = "shown.lua" }, "shown.lua" },
  },
})

T["from outside"]["with %s, CTRL-^ and CTRL-O lead to the code it hid"]["(%s)"] = function(_, opts, name)
  if opts.path then
    child.lua([[
      assert(_G.S.show({ title = "Doc", path = vim.fn.getcwd() .. "/shown.lua" }))
    ]])
  else
    child.lua("_G.doc()")
  end
  eq(state().name, name)
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "other.lua", { 7, 0 }, "main.lua" })
  eq(now.jumps[#now.jumps], "main.lua:20:3")
  eq(has_jump(now, name), false)
  eq(child.lua_get("_G.press('<C-o>')"), { "main.lua", 20, 3 })
  -- Back again, then the alternate file.
  eq(child.lua_get("_G.press('1<Tab>')"), { "other.lua", 7, 0 })
  eq(child.lua_get("_G.press('<C-^>')")[1], "main.lua")
  eq(child.lua_get("_G.S.list()[1].title"), "Doc")
end

T["from outside"]["the file the document shows is opened as from the code it hid"] = function()
  child.lua([[assert(_G.S.show({ title = "Doc", path = vim.fn.getcwd() .. "/shown.lua" }))]])
  eq(child.lua_get("_G.open('shown.lua', 9)"), true)
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "shown.lua", { 9, 0 }, "main.lua" })
  eq(child.lua_get("vim.bo[vim.api.nvim_win_get_buf(_G.code)].readonly"), false)
  eq(child.lua_get("_G.press('<C-o>')"), { "main.lua", 20, 3 })
end

T["from outside"]["the hidden file itself: at its cursor, the document in neither"] = function()
  child.lua("_G.doc()")
  local before = state()
  eq(child.lua_get("_G.open('main.lua')"), true)
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "main.lua", { 20, 3 }, "alt.lua" })
  eq(now.jumps, before.jumps)

  -- The open went into the window: back outside.
  child.lua("vim.api.nvim_set_current_win(_G.outside); _G.doc()")
  eq(child.lua_get("_G.open('main.lua', 40)"), true)
  now = state()
  eq({ now.name, now.cursor, now.alt }, { "main.lua", { 40, 0 }, "alt.lua" })
  eq(now.jumps[#now.jumps], "main.lua:20:3")
  eq(has_jump(now, "Doc"), false)
  eq(child.lua_get("_G.press('<C-o>')"), { "main.lua", 20, 3 })
end

T["from outside"]["the opened buffer keeps its 'bufhidden', its view and its window options"] = function()
  child.lua([[
    vim.api.nvim_create_autocmd("BufReadPost", {
      pattern = "*/other.lua",
      callback = function()
        vim.bo.bufhidden = "wipe"
        vim.wo[0][0].foldcolumn = "3"
        vim.api.nvim_win_set_cursor(0, { 50, 2 })
        vim.cmd("normal! zt")
      end,
    })
    _G.events = {}
    _G.doc()
    vim.api.nvim_create_autocmd({ "BufEnter", "BufLeave", "BufWinEnter", "BufHidden" }, {
      pattern = "*/main.lua",
      callback = function(ev)
        table.insert(_G.events, ev.event)
      end,
    })
  ]])
  eq(child.lua_get("_G.open('other.lua')"), true)
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "other.lua", { 50, 2 }, "main.lua" })
  eq(
    child.lua_get([[vim.api.nvim_win_call(_G.code, function()
      return { vim.bo.bufhidden, vim.wo.foldcolumn, vim.fn.line("w0") }
    end)]]),
    { "wipe", "3", 50 }
  )
  eq(child.lua_get("_G.events"), {})
end

T["from outside"]["with 'nohidden' the code it hid stays loaded, with its undo history"] = function()
  child.lua([[
    vim.o.hidden = false
    vim.api.nvim_buf_set_lines(_G.main, 0, 1, false, { "changed" })
    vim.api.nvim_buf_call(_G.main, function()
      vim.cmd("silent write")
    end)
    _G.doc()
  ]])
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  eq(state().name, "other.lua")
  eq(child.lua_get("{ vim.api.nvim_buf_is_loaded(_G.main), vim.bo[_G.main].bufhidden }"), { true, "" })
  eq(child.lua_get("vim.fn.undotree(_G.main).seq_last"), 1)
  eq(child.lua_get("_G.press('<C-o>')"), { "main.lua", 20, 3 })
end

T["from outside"]["an autocommand that enters another window changes nothing of it"] = function()
  child.lua([[
    _G.doc()
    vim.api.nvim_create_autocmd("BufReadPost", {
      pattern = "*/other.lua",
      callback = function()
        vim.api.nvim_set_current_win(_G.outside)
      end,
    })
    _G.scratch = vim.api.nvim_win_get_buf(_G.outside)
  ]])
  eq(child.lua_get("_G.open('other.lua')"), true)
  local now = state()
  eq({ now.name, now.alt, now.jumps[#now.jumps] }, { "other.lua", "main.lua", "main.lua:20:3" })
  eq(child.lua_get("vim.api.nvim_win_get_buf(_G.outside) == _G.scratch"), true)
end

T["from inside, CTRL-O goes back to the document and the alternate file stays"] = MiniTest.new_set({
  parametrize = {
    { "open()", "_G.open('other.lua', 7)" },
    { "a link", "require('duet.links').open({ path = 'other.lua', line = 7 })" },
  },
})

T["from inside, CTRL-O goes back to the document and the alternate file stays"]["(%s)"] = function(_, open)
  child.lua([[
    _G.doc({ focus = true })
    vim.api.nvim_win_set_cursor(0, { 2, 1 })
  ]])
  eq(child.lua_get(open), true)
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "other.lua", { 7, 0 }, "alt.lua" })
  eq(child.lua_get("_G.press('<C-o>')"), { "Doc", 2, 1 })
end

T["no code to go back to"] = MiniTest.new_set()

T["no code to go back to"]["the hidden buffer gone"] = MiniTest.new_set({
  parametrize = { { "bwipeout", false }, { "bwipeout", true }, { "bdelete", false }, { "bdelete", true } },
})

T["no code to go back to"]["the hidden buffer gone"]["(%s, from inside: %s)"] = function(cmd, inside)
  child.lua(
    [[
    local cmd, inside = ...
    _G.doc({ focus = inside })
    vim.cmd[cmd](_G.main)
  ]],
    { cmd, inside }
  )
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  local now = state()
  eq({ now.name, now.alt }, { "other.lua", "alt.lua" })
  eq(has_jump(now, "Doc"), inside)
end

T["no code to go back to"]["a start screen's window, after a document closed there"] = MiniTest.new_set({
  parametrize = { { "hide" }, { "wipe" } },
})

T["no code to go back to"]["a start screen's window, after a document closed there"]["('bufhidden' %s)"] = function(
  bufhidden
)
  child.lua(
    [[
    local bufhidden = ...
    vim.api.nvim_win_call(_G.code, function()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.cmd("keepalt buffer " .. buf)
      vim.bo[buf].filetype = "alpha"
      vim.bo[buf].bufhidden = bufhidden
    end)
    _G.doc()
    assert(_G.S.close())
  ]],
    { bufhidden }
  )
  eq(state().alt, "alt.lua")
  child.lua([[_G.doc({ title = "Next" })]])
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  local now = state()
  eq(now.name, "other.lua")
  eq({ now.alt == "Doc", now.alt == "Next" }, { false, false })
end

T["no code to go back to"]["a start screen's window, after one document or two"] = MiniTest.new_set({
  parametrize = { { 1 }, { 2 } },
})

T["no code to go back to"]["a start screen's window, after one document or two"]["(%d)"] = function(count)
  child.lua(
    [[
    vim.api.nvim_win_call(_G.code, function()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.cmd("keepalt buffer " .. buf)
      vim.bo[buf].filetype = "alpha"
    end)
    _G.doc()
    if ... == 2 then
      _G.doc({ title = "Next" })
    end
  ]],
    { count }
  )
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  local now = state()
  eq({ now.name, now.alt }, { "other.lua", "alt.lua" })
  eq({ has_jump(now, "Doc"), has_jump(now, "Next") }, { false, false })
end

T["a failed open"] = MiniTest.new_set()

T["a failed open"]["%s leaves the document's window as it was"] = MiniTest.new_set({
  parametrize = { { "outside" }, { "inside" } },
})

T["a failed open"]["%s leaves the document's window as it was"]["(without leaving the document)"] = function(where)
  child.lua(
    [[
    _G.doc({ focus = ... == "inside" })
    -- Aborts `:edit` before it leaves the document.
    vim.api.nvim_create_autocmd("BufLeave", {
      pattern = "duet://show/Doc",
      once = true,
      callback = function()
        error("cannot leave")
      end,
    })
  ]],
    { where }
  )
  local before = state()
  eq(type(child.lua_get("_G.open('other.lua', 7)")), "string")
  eq(state(), before)
  eq(before.name, "Doc")
  child.lua("vim.api.nvim_set_current_win(_G.code)")
  child.type_keys("q")
  local now = state()
  eq({ now.name, now.cursor, now.alt }, { "main.lua", { 20, 3 }, "alt.lua" })
end

T["a failed open"]["after leaving the document shows it again, with its alternate file and `q`"] = function()
  child.lua([[
    _G.doc()
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/other.lua",
      callback = function()
        error("cannot read")
      end,
    })
  ]])
  eq(type(child.lua_get("_G.open('other.lua', 7)")), "string")
  local now = state()
  eq({ now.name, now.alt }, { "Doc", "alt.lua" })
  child.lua("vim.api.nvim_set_current_win(_G.code)")
  child.type_keys("q")
  now = state()
  eq({ now.name, now.cursor, now.alt }, { "main.lua", { 20, 3 }, "alt.lua" })
end

T["an ordinary code window: the file it showed is the alternate file and the jump"] = function()
  -- With duet.show loaded, and a document closed there before.
  child.lua("_G.doc(); assert(_G.S.close())")
  eq(child.lua_get("_G.open('other.lua', 7)"), true)
  local now = state()
  eq({ now.name, now.alt, now.jumps[#now.jumps] }, { "other.lua", "main.lua", "main.lua:20:3" })
end

return T
