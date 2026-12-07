-- The files a review's annotations are on that it does not list (#382), in a child Neovim on
-- the fixture repository of tests/review_ui_helpers.lua: listed after the changes as context
-- files when the new side has them, the annotations that cannot be shown (a file gone, the old
-- side of a context file) counted on open, skipped by ]a and refused by @ with the reason.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality
local h = dofile("tests/helpers.lua")

local child = h.new_child()

local ui = dofile("tests/review_ui_helpers.lua")

local RANGE = ui.RANGE

-- The fixture repository of the case running (see ui.new_set()).
local root

local T = ui.new_set(child, function(r)
  root = r
end)

-- In the child: `_G.seeded(spec, annotations)` resolves `spec`, adds `annotations` to its
-- store and opens its review on that store in `_G.v`, then waits for its first file;
-- `_G.paths()` gives the listed files as `path` or `path [context]`; `_G.asked` counts the
-- source's context_files() calls.
local SEED = [[
  local source = require("duet.review.source")
  _G.asked = 0
  _G.seeded = function(spec, annotations)
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    local real = src.context_files
    src.context_files = function(self, paths, cb)
      _G.asked = _G.asked + 1
      if _G.fail then
        return vim.schedule(function()
          cb(nil, "source: boom")
        end)
      end
      return real(self, paths, cb)
    end
    local store = assert(_G.ui.open_store(src))
    for _, a in ipairs(annotations) do
      assert(store:add(a))
    end
    _G.v = assert(_G.open_view(src, { spec = spec, store = store }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
  end
  _G.paths = function()
    return vim.tbl_map(function(file)
      return file.path .. (file.context and " [context]" or "")
    end, _G.v.files)
  end
  _G.messages = function()
    return vim.tbl_map(function(note)
      return note.msg
    end, _G.notes)
  end
]]

local CHANGES = { "add.txt", "del.txt", "mod.lua", "ren_new.txt" }

---@param ... string
---@return string[]
local function with(...)
  return vim.list_extend(vim.deepcopy(CHANGES), { ... })
end

T["context files"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua(SEED)
    end,
  },
})

-- work.lua is unchanged between HEAD~1 and HEAD.
T["context files"]["a file annotated that the review does not list is listed last as context"] = function()
  child.lua("_G.seeded(...)", {
    RANGE,
    {
      { file = "work.lua", side = "+", start_line = 2, text = "why y?" },
      { file = "mod.lua", side = "+", start_line = 2, text = "why B?" },
    },
  })
  eq(child.lua("return _G.paths()"), with("work.lua [context]"))
  eq(child.lua("return _G.asked"), 1)
  eq(child.lua("return _G.messages()"), {})
  -- In the panel: no status nor counts, the path in line with the others', then the tag.
  local lines = child.lua("return _G.panel_lines()")
  local mod_col = assert(lines[#lines - 2]:find("mod.lua", 1, true))
  eq(lines[#lines], (" "):rep(mod_col - 1) .. "work.lua [context]  [1]")
  -- ]a reaches it after the changes, shown alone in its pane at its line.
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.type_keys("]a")
  child.lua("_G.shown('mod.lua')")
  child.type_keys("]a")
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  eq(child.lua("return { _G.v.renderer:windows().old == nil, _G.v:cursor_location() }"), {
    true,
    { side = "+", line = 2 },
  })
end

T["context files"]["annotations on its own files only: no file added, the source not asked"] = function()
  child.lua("_G.seeded(...)", { RANGE, { { file = "mod.lua", side = "-", start_line = 2, text = "b" } } })
  eq(child.lua("return { _G.paths(), _G.asked, _G.messages() }"), { CHANGES, 0, {} })
end

T["context files"]["a walkthrough's own context file and an annotated one are listed once"] = function()
  local spec = vim.tbl_extend("force", RANGE, { context = { "work.lua" } })
  child.lua("_G.seeded(...)", { spec, { { file = "work.lua", side = "+", start_line = 1, text = "x" } } })
  eq(child.lua("return { _G.paths(), _G.asked }"), { with("work.lua [context]"), 0 })
end

T["context files"]["a file gone and the old side of a context file: counted once, @ says why, ]a skips them"] = function()
  child.lua("_G.seeded(...)", {
    RANGE,
    {
      { file = "work.lua", side = "-", start_line = 1, end_line = 2, text = "old side" },
      { file = "gone.lua", side = "+", start_line = 1, text = "gone" },
      { file = "work.lua", side = "+", start_line = 3, text = "z" },
    },
  })
  eq(child.lua("return _G.paths()"), with("work.lua [context]"))
  local count = "[duet] review: 2 annotations cannot be shown here; @ lists them and says why"
  eq(child.lua("return _G.messages()"), { count })
  -- A listing again with the same count says nothing more.
  child.lua("_G.v:load()")
  -- Listed again, and the file shown again from the new list.
  eq(child.lua("return _G.wait(function() return _G.asked == 2 and _G.v.loading == nil and not _G.v.stale end)"), true)
  eq(child.lua("return _G.messages()"), { count })

  -- ]a goes to the one annotation that can be shown, and stays there.
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.type_keys("]a")
  eq(child.lua("return _G.shown('work.lua')"), "work.lua")
  eq(child.lua("return _G.v:cursor_location()"), { side = "+", line = 3 })
  child.type_keys("]a")
  eq(child.lua("return { _G.v.shown, _G.v:cursor_location() }"), { "work.lua", { side = "+", line = 3 } })
  -- Drawn without error: the old-side one has no window; the other has its sign and text.
  eq(
    child.lua([[
      local buf = vim.api.nvim_win_get_buf(_G.v.renderer:windows().new)
      return #vim.api.nvim_buf_get_extmarks(buf, _G.v.annotator.ns, 0, -1, {})
    ]]),
    2
  )

  -- @ lists all three and says why it cannot go to the two.
  child.lua([[
    vim.ui.select = function(items, opts, cb)
      _G.items = vim.tbl_map(opts.format_item, items)
      cb(items[_G.pick])
    end
    h.record_notify()
  ]])
  child.lua("_G.pick = 1")
  child.type_keys("@")
  eq(child.lua("return _G.items"), { "gone.lua:1 (+) gone", "work.lua:1-2 (-) old side", "work.lua:3 (+) z" })
  child.lua("_G.pick = 2")
  child.type_keys("@")
  eq(child.lua("return _G.messages()"), {
    ("[duet] review: gone.lua is not in %s: its annotation cannot be shown"):format(ui.short(root, "HEAD")),
    "[duet] review: work.lua:1-2 (-) is on the old side of a file shown for context only",
  })
  -- Every annotation is kept.
  eq(child.lua("return _G.v:annotations() and #_G.v:annotations()"), 3)
end

T["context files"]["a file shown alone: an annotation on its other side cannot be shown, @ says why"] = function()
  -- review.collapse_empty_side (#429): add.txt alone on its new side, del.txt on its old one.
  child.lua("_G.collapse(true)")
  child.lua("_G.seeded(...)", {
    RANGE,
    {
      { file = "add.txt", side = "-", start_line = 1, text = "old of added" },
      { file = "add.txt", side = "+", start_line = 1, text = "new of added" },
      { file = "del.txt", side = "+", start_line = 1, text = "new of deleted" },
      { file = "del.txt", side = "-", start_line = 1, text = "old of deleted" },
      { file = "del.txt", file_level = true, text = "the file" },
    },
  })
  eq(child.lua("return _G.messages()"), {
    "[duet] review: 2 annotations cannot be shown here; @ lists them and says why",
  })
  child.lua([[
    vim.ui.select = function(items, opts, cb)
      cb(items[_G.pick])
    end
    h.record_notify()
  ]])
  -- @ refuses the two on the side not shown (sorted by file, then line, then side).
  local refused = {}
  for pick = 1, 5 do
    child.lua("_G.pick = ...", { pick })
    child.type_keys("@")
    vim.list_extend(refused, child.lua("return _G.messages()"))
    child.lua("h.record_notify()")
  end
  eq(refused, {
    "[duet] review: add.txt:1 (-) is on the old side of an added file, shown alone",
    "[duet] review: del.txt:1 (+) is on the new side of a deleted file, shown alone",
  })
  -- @ went to the annotations it could show, on later turns: add.txt shown last (the latest
  -- show wins), alone.
  child.lua([[
    _G.done = nil
    _G.v:show("add.txt", "+", 1, function(ok)
      _G.done = ok
    end)
    assert(_G.wait(function()
      return _G.done ~= nil
    end), "add.txt not shown")
  ]])
  eq(child.lua("return { _G.done, _G.v.renderer:windows().old == nil }"), { true, true })
  -- With the option off, a file shown later has both sides; the one shown keeps its pane until
  -- it is shown again: what the screen shows.
  child.lua("_G.collapse(false)")
  local function hidden()
    return child.lua([[
      local out = {}
      for _, a in ipairs(_G.v:annotations()) do
        if _G.v:hidden_reason(a) then
          out[#out + 1] = a.file .. ":" .. a.side
        end
      end
      return out
    ]])
  end
  eq(child.lua("return _G.v.shown"), "add.txt")
  eq(hidden(), { "add.txt:-" })
  child.lua("_G.v:open_file(1)")
  child.lua("_G.wait(function() return _G.v.renderer:windows().old ~= nil end)")
  eq(hidden(), {})
end

T["context files"]["the source failing to tell: the changes listed alone, the annotation not in the review"] = function()
  child.lua("_G.fail = true")
  child.lua("_G.seeded(...)", { RANGE, { { file = "work.lua", side = "+", start_line = 1, text = "x" } } })
  eq(child.lua("return { _G.paths(), _G.asked }"), { CHANGES, 1 })
  eq(child.lua("return _G.messages()"), {
    "[duet] review: cannot list the annotated files: source: boom",
    "[duet] review: 1 annotation cannot be shown here; @ lists them and says why",
  })
  child.lua("vim.api.nvim_set_current_win(_G.v.renderer:windows().new)")
  child.lua("h.record_notify()")
  child.type_keys("]a")
  eq(child.lua("return _G.messages()"), { "[duet] review: no annotation can be shown here (@ lists them)" })
end

T["context files"]["only context files listed: the first one is shown"] = function()
  -- Nothing staged: the index has no changes, and the annotated file is still reachable.
  child.lua("_G.seeded(...)", { { staged = true }, { { file = "work.lua", side = "+", start_line = 2, text = "y" } } })
  eq(child.lua("return { _G.paths(), _G.v.shown }"), { { "work.lua [context]" }, "work.lua" })
  eq(child.lua("return _G.panel_lines()[3]"), ">  work.lua [context]  [1]")
end

T["context files"]["while the files are being listed, @ says so"] = function()
  child.lua("_G.seeded(...)", { RANGE, { { file = "work.lua", side = "+", start_line = 2, text = "y" } } })
  -- A listing that never ends: the source never tells the context files.
  child.lua([[
    _G.v.source.context_files = function() end
    _G.v.files = nil
    _G.v:load()
    vim.ui.select = function(items, _, cb)
      cb(items[1])
    end
    h.record_notify()
    vim.api.nvim_set_current_win(_G.v.renderer:windows().new)
  ]])
  child.type_keys("@")
  eq(child.lua("return _G.messages()"), { "[duet] review: the files are still being listed" })
end

return T
