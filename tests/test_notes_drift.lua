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

T["check()"]["two notes whose lines traded places trade places"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    note(1)
    note(3)
    set({ "c", "b", "a" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), vim.tbl_map(function(a) return a.text end, store:list()), #newly }
  ]])
  eq(got, { { { "1", false, 1 }, { "3", false, 3 } }, { "n3", "n1" }, 0 })
end

T["check()"]["two notes whose lines are found at one place both stay, stale"] = function()
  local got = child.lua([[
    buf({ "a", "b", "a" })
    note(1)
    note(3)
    set({ "x", "a", "x", "x" })
    local newly = D.check(store, "a.lua", buffer)
    return { state(), #newly }
  ]])
  eq(got, { { { "1", true, 1 }, { "3", true, 3 } }, 2 })
end

T["check()"]["compares a line that is not valid UTF-8 as the store keeps it"] = function()
  local got = child.lua([[
    buf({ "a", "b\255", "c" })
    note(2)
    local updates = 0
    local update = store.update
    store.update = function(...)
      updates = updates + 1
      return update(...)
    end
    D.written(store, "a.lua", buffer, function() return false end)
    store.update = update
    set({ "x", "a", "b\255", "c" })
    local newly = D.check(store, "a.lua", buffer)
    return { updates, state(), #newly }
  ]])
  eq(got, { 0, { { "3", false, 3 } }, 0 })
end

T["written()"] = MiniTest.new_set()

T["written()"]["a stale note whose lines are back is current there; a kept one is left alone"] = function()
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

T["written()"]["a stale note moved by edits is saved at its place now, where check() keeps it"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    local id = note(2)
    set({ "a", "c" })
    D.check(store, "a.lua", buffer)
    -- Two lines typed above it, which it followed, then written.
    set({ "new", "new", "a", "c" })
    store:update(id, { start_line = 4 })
    D.written(store, "a.lua", buffer, function() return false end)
    local after = state()
    D.check(store, "a.lua", buffer)
    return { after, state(), store:get(id).saved }
  ]])
  eq(got, { { { "4", true, 4 } }, { { "4", true, 4 } }, { start_line = 4, lines = { "b" } } })
end

T["make_current()"] = MiniTest.new_set()

T["make_current()"]["a stale note is current where it is drawn, with its lines there"] = function()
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

T["make_current()"]["a current note's text saved over unsaved edits keeps its lines on disk"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c" })
    local id = note(2)
    -- Its line edited, not written; then its text saved.
    set({ "a", "B", "c" })
    D.make_current(store, id, buffer)
    local saved = store:get(id).saved
    -- The edit thrown away (:e!).
    set({ "a", "b", "c" })
    local newly = D.check(store, "a.lua", buffer)
    return { saved, state(), #newly }
  ]])
  eq(got, { { start_line = 2, lines = { "b" } }, { { "2", false, 2 } }, 0 })
end

T["make_current()"]["a note added again over more lines takes the lines of its new range"] = function()
  local got = child.lua([[
    buf({ "a", "b", "c", "d" })
    local id = note(2)
    -- Added again at its line, over lines 2-4 (a Visual `add`).
    assert(store:add({ file = "a.lua", side = " ", start_line = 2, end_line = 4, text = "n2" }))
    D.make_current(store, id, buffer)
    local saved = store:get(id).saved
    D.check(store, "a.lua", buffer)
    return { saved, state() }
  ]])
  eq(got, { { start_line = 2, end_line = 4, lines = { "b", "c", "d" } }, { { "2-4", false, 2 } } })
end

T["check_missing()"] = MiniTest.new_set()

T["check_missing()"]["marks stale the line notes of a file gone from disk"] = function()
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

T["check_missing()"]["the notes of a new file a buffer holds, not written yet, are not stale"] = function()
  local got = child.lua([[
    local root = vim.fn.stdpath("state") .. "/root"
    vim.fn.mkdir(root, "p")
    local b = vim.fn.bufadd(root .. "/new.lua")
    vim.fn.bufload(b)
    store:add({ file = "new.lua", side = " ", start_line = 1, text = "n" })
    D.new_file(b, true)
    local new = #D.check_missing(store, root)
    -- Written, then deleted: stale.
    D.new_file(b, false)
    return { new, #D.check_missing(store, root) }
  ]])
  eq(got, { 0, 1 })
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
