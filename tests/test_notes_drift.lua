-- Integration tests of duet.notes.drift in a child Neovim: a store of notes and a buffer that
-- holds their file. check() moves the notes to where their saved lines are, or marks them stale;
-- a note without saved lines takes them; written() and make_current() take the buffer's lines;
-- check_missing() marks the notes of a file gone; warn() warns once per turn.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: `_G.D` the module, `_G.store` a store of its own, `_G.buf(lines)` a buffer that
-- holds `lines`, `_G.note(line, end_line?)` a note of a.lua there with its lines saved from
-- `_G.buffer`, and `_G.state()` the notes as `{ place, stale, saved start }`.
local PRELUDE = [[
  _G.D = require("duet.notes.drift")
  local S = require("duet.review.store")
  -- Each case's own: the last one's was saved when its Neovim exited.
  local dir = vim.fn.stdpath("state") .. "/drift"
  vim.fn.delete(dir, "rf")
  _G.store = assert(S.Store.new("drift", { dir = dir, debounce_ms = 60000 }))
  _G.buf = function(lines)
    local b = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
    _G.buffer = b
    return b
  end
  _G.note = function(line, end_line, text)
    local a = assert(store:add({ file = "a.lua", side = " ", start_line = line, end_line = end_line, text = text or ("n" .. line) }))
    D.make_current(store, a.id, _G.buffer)
    return a.id
  end
  _G.state = function()
    return vim.tbl_map(function(a)
      local place = a.file_level and "file" or a.end_line and (a.start_line .. "-" .. a.end_line) or tostring(a.start_line)
      return { place, a.stale or false, a.saved and a.saved.start_line or false }
    end, store:list())
  end
  _G.set = function(lines)
    vim.api.nvim_buf_set_lines(_G.buffer, 0, -1, false, lines)
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE)
    end,
    post_once = child.stop,
  },
})

T["check()"] = MiniTest.new_set()

T["check()"]["moves a note to where its saved lines are; one whose lines are gone is stale at its saved place"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c", "d", "e" })
    note(2)
    note(4, 5)
    -- The file changed: two lines on top, "b" gone.
    set({ "x", "y", "a", "c", "d", "e" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), vim.tbl_map(function(a) return a.start_line end, newly) }
  ]])
  eq(got, { { { "2", true, 2 }, { "5-6", false, 5 } }, { 2 } })
end

T["check()"]["undoes a move the store has that is not on disk (unsaved edits thrown away)"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    local id = note(2)
    -- Moved by an edit never saved.
    store:update(id, { start_line = 3 })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), #newly }
  ]])
  eq(got, { { { "2", false, 2 } }, 0 })
end

T["check()"]["a stale note is current again once its lines are back"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    note(2)
    set({ "a", "c" })
    local first = #D.check(store, "a.lua", buffer)
    set({ "z", "a", "b", "c" })
    local second = #D.check(store, "a.lua", buffer)
    return { state(), first, second }
  ]])
  eq(got, { { { "3", false, 3 } }, 1, 0 })
end

T["check()"]["a note without saved lines takes its stored place's; past the end of the buffer, it is stale"] = function()
  local got = child.lua([[
    buf({ "a", "b" })
    store:add({ file = "a.lua", side = " ", start_line = 2, text = "old" })
    store:add({ file = "a.lua", side = " ", start_line = 5, text = "past" })
    store:add({ file = "a.lua", file_level = true, text = "file" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), #newly, store:list()[2].saved }
  ]])
  eq(
    got,
    { { { "file", false, false }, { "2", false, 2 }, { "5", true, false } }, 1, { start_line = 2, lines = { "b" } } }
  )
end

T["check()"]["one moving onto the old place of another goes once that one moved"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    note(1)
    note(2)
    set({ "x", "a", "b", "c" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), #newly }
  ]])
  eq(got, { { { "2", false, 2 }, { "3", false, 3 } }, 0 })
end

T["check()"]["a move onto a place another note keeps leaves the one that moves stale"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c", "d" })
    note(1)
    note(3)
    -- "a" goes to line 3, where the note of "c" (gone) stays.
    set({ "x", "y", "a", "d" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), #newly }
  ]])
  eq(got, { { { "1", true, 1 }, { "3", true, 3 } }, 2 })
end

T["written()"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    local current = note(1)
    note(3)
    set({ "a", "b" })
    D.check(store, "a.lua", buffer)
    -- Typed back below, and a line above the current note: written.
    set({ "new", "a", "b", "c" })
    store:update(current, { start_line = 2 })
    local changed = D.written(store, "a.lua", buffer, function() return false end)
    local after = state()
    -- A kept one is left alone.
    set({ "a", "b", "c" })
    D.written(store, "a.lua", buffer, function(id) return id == current end)
    return { changed, after, state() }
  ]])
  eq(got, { true, { { "2", false, 2 }, { "4", false, 4 } }, { { "2", false, 2 }, { "4", false, 4 } } })
end

T["make_current()"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c", "d" })
    local id = note(3, 4)
    set({ "a", "b" })
    D.check(store, "a.lua", buffer)
    local stale = state()
    D.make_current(store, id, buffer)
    return { stale, state(), store:get(id).saved }
  ]])
  eq(got, { { { "3-4", true, 3 } }, { { "2", false, 2 } }, { start_line = 2, lines = { "b" } } })
end

T["check_missing()"] = function()
  local got = child.lua([[
    local root = vim.fn.stdpath("state") .. "/root"
    vim.fn.mkdir(root, "p")
    vim.fn.writefile({ "x" }, root .. "/here.lua")
    store:add({ file = "here.lua", side = " ", start_line = 1, text = "h" })
    store:add({ file = "gone.lua", side = " ", start_line = 1, text = "g" })
    store:add({ file = "gone.lua", file_level = true, text = "f" })
    store:add({ file = root .. "/also-gone.lua", side = " ", start_line = 2, text = "abs" })
    local newly = vim.tbl_map(function(a) return a.text end, D.check_missing(store, root))
    local again = #D.check_missing(store, root)
    table.sort(newly)
    return {
      newly,
      again,
      vim.tbl_map(function(a) return { a.text, a.stale or false } end, store:list()),
    }
  ]])
  eq(got[1], { "abs", "g" })
  eq(got[2], 0)
  table.sort(got[3], function(a, b)
    return a[1] < b[1]
  end)
  eq(got[3], { { "abs", true }, { "f", false }, { "g", true }, { "h", false } })
end

T["warn()"] = function()
  child.lua([[
    _G.notes = {}
    require("duet.util").notify = function(msg, level)
      table.insert(_G.notes, { msg, level })
    end
    D.warn({})
    D.warn({ { file = "a.lua" } })
    D.warn({ { file = "b.lua" }, { file = "a.lua" } })
  ]])
  h.wait(function()
    return #child.lua_get("_G.notes") > 0
  end)
  h.settle(50)
  eq(child.lua_get("_G.notes"), {
    {
      "notes: 3 notes went stale, their lines are gone (a.lua, b.lua): still sent at their old lines",
      vim.log.levels.WARN,
    },
  })
end

return T
