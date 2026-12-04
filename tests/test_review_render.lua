-- Tests of the renderer's choice (issue #27): duet.review.render (review.renderer: resolve(),
-- active(), the `review` health section) and duet.review.render.codediff's conversion of
-- codediff's changes to hunks. codediff.nvim itself is stubbed here, so these run without it;
-- the renderer contract against the real codediff is in tests/test_review_ui.lua
-- and tests/test_review_ui_renderer.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: `_G.stub(installed, loads)` makes duet.review.render.codediff say whether
-- codediff.nvim is installed and loads (its factory is `_G.codediff_new`).
local PRELUDE = [[
  _G.codediff_new = function() end
  _G.stub = function(installed, loads)
    local real = require("duet.review.render.codediff")
    package.loaded["duet.review.render.codediff"] = setmetatable({
      installed = function()
        if installed then
          return true
        end
        return false, "codediff.nvim is not installed (not on 'runtimepath')"
      end,
      load = function()
        if loads then
          return true
        end
        return false, installed and "cannot load codediff.core.diff: no library" or "codediff.nvim is not installed (not on 'runtimepath')"
      end,
      usable = function()
        if installed then
          return true
        end
        return false, "codediff.nvim is not installed (not on 'runtimepath')"
      end,
      version = function()
        return installed and "4.0.8" or nil
      end,
      new = _G.codediff_new,
    }, { __index = real })
  end
  _G.resolve = function(name)
    local factory, err, chosen = require("duet.review.render").resolve(name)
    local which = factory == _G.codediff_new and "codediff"
      or factory == require("duet.review.render.native").new and "native"
      or vim.NIL
    return { which, err or vim.NIL, chosen or vim.NIL }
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

local NOT_INSTALLED = "codediff.nvim is not installed (not on 'runtimepath')"

T["resolve"] = MiniTest.new_set({
  parametrize = {
    { "native", "native", false, false, { "native", vim.NIL, "native" } },
    { "codediff, loaded", "codediff", true, true, { "codediff", vim.NIL, "codediff" } },
    {
      "codediff, not installed: an error",
      "codediff",
      false,
      false,
      { vim.NIL, "review: the codediff renderer: " .. NOT_INSTALLED, vim.NIL },
    },
    {
      "codediff, failing to load: an error",
      "codediff",
      true,
      false,
      { vim.NIL, "review: the codediff renderer: cannot load codediff.core.diff: no library", vim.NIL },
    },
    { "auto, loaded: codediff", "auto", true, true, { "codediff", vim.NIL, "codediff" } },
    { "auto, not installed: native", "auto", false, false, { "native", vim.NIL, "native" } },
    { "auto, failing to load: native", "auto", true, false, { "native", vim.NIL, "native" } },
  },
})

T["resolve"]["%s"] = function(_, name, installed, loads, want)
  child.lua("_G.stub(...)", { installed, loads })
  eq(child.lua("return _G.resolve(...)", { name }), want)
end

T["resolve"]["reads review.renderer, native by default"] = function()
  child.lua("_G.stub(true, true)")
  eq(child.lua("return _G.resolve()"), { "native", vim.NIL, "native" })
  child.lua("require('duet').setup({ review = { renderer = 'codediff' } })")
  eq(child.lua("return _G.resolve()"), { "codediff", vim.NIL, "codediff" })
end

T["resolve"]["a view does not open when the renderer named cannot load"] = function()
  child.lua("_G.stub(false, false)")
  child.lua("require('duet').setup({ review = { renderer = 'codediff' } })")
  local root = h.git_repo({ { files = { ["a.txt"] = "a\n" }, message = "initial" }, { files = { ["a.txt"] = "b\n" } } })
  local got = child.lua(
    [[
    vim.cmd.cd(...)
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb) source.resolve({}, cb) end))
    local tabs = #vim.api.nvim_list_tabpages()
    local view, err = require("duet.review.ui").open(src, {})
    return { view == nil, err, #vim.api.nvim_list_tabpages() - tabs }
  ]],
    { root }
  )
  vim.fn.delete(root, "rf")
  eq(got, { true, "review: the codediff renderer: " .. NOT_INSTALLED, 0 })
end

T["active"] = MiniTest.new_set({
  parametrize = {
    { "native", "native", false, { "native", 'review.renderer is "native"' } },
    {
      "auto, installed",
      "auto",
      true,
      { "codediff", 'review.renderer is "auto" and codediff.nvim is installed' },
    },
    { "auto, not installed", "auto", false, { "native", 'review.renderer is "auto" and ' .. NOT_INSTALLED } },
    {
      "codediff, not installed",
      "codediff",
      false,
      { "codediff", 'review.renderer is "codediff", but ' .. NOT_INSTALLED },
    },
  },
})

T["active"]["%s"] = function(_, name, installed, want)
  child.lua("_G.stub(...)", { installed, installed })
  child.lua("require('duet').setup({ review = { renderer = ... } })", { name })
  eq(child.lua("return { require('duet.review.render').active() }"), want)
end

T["health"] = MiniTest.new_set({
  parametrize = {
    { "native", "native", false, 'OK renderer: native (review.renderer is "native")' },
    {
      "codediff installed",
      "auto",
      true,
      'OK renderer: codediff 4.0.8 (review.renderer is "auto" and codediff.nvim is installed)',
    },
    {
      "codediff not installed",
      "codediff",
      false,
      'ERROR renderer: codediff, not available (review.renderer is "codediff", but ' .. NOT_INSTALLED .. ")",
    },
  },
})

T["health"]["%s"] = function(_, name, installed, want)
  child.lua("_G.stub(...)", { installed, installed })
  child.lua("require('duet').setup({ review = { renderer = ... } })", { name })
  child.cmd("checkhealth duet")
  local report = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  if not report:find(want, 1, true) then
    error(("the report does not have %q:\n%s"):format(want, report))
  end
end

-- In the child: a fake codediff.nvim in directory `...` (`_G.fake_dir`), not on 'runtimepath'
-- yet, the only one (a real one from $DUET_TEST_CODEDIFF is taken off): its diff module fails
-- to load (no library) unless `_G.lib_ok`, counting its tries in `_G.diff_loads` and keeping
-- $VSCODE_DIFF_NO_AUTO_INSTALL in `_G.auto_env`; its installer's needs_update() is
-- `_G.needs_update`, its calls counted in `_G.update_checks`.
local FAKE = [[
  local dir = ...
  for _, path in ipairs(vim.opt.runtimepath:get()) do
    if #vim.fn.glob(path .. "/lua/codediff", true, true) > 0 then
      vim.opt.runtimepath:remove(path)
    end
  end
  local function write(rel, lines)
    vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. rel), "p")
    vim.fn.writefile(lines, dir .. "/" .. rel)
  end
  write("lua/codediff/core/diff.lua", {
    "_G.diff_loads = (_G.diff_loads or 0) + 1",
    "_G.auto_env = vim.env.VSCODE_DIFF_NO_AUTO_INSTALL or vim.NIL",
    "if not _G.lib_ok then error('no library', 0) end",
    "return {}",
  })
  write("lua/codediff/core/installer/libvscode_diff.lua", {
    "return { needs_update = function()",
    "  _G.update_checks = (_G.update_checks or 0) + 1",
    "  return _G.needs_update == true",
    "end }",
  })
  for _, rel in ipairs({ "ui/core", "ui/highlights", "config" }) do
    write("lua/codediff/" .. rel .. ".lua", { "return {}" })
  end
  write("lua/codediff/version.lua", { "return { VERSION = '4.0.8' }" })
  _G.fake_dir = dir
]]

local NO_LIBRARY = "cannot load codediff.core.diff: no library"
local NEEDS_INSTALL =
  "codediff.nvim's diff library is missing or out of date: run :CodeDiff install, then :checkhealth duet"
local NO_FFI = "codediff.nvim needs LuaJIT's ffi, which this Neovim does not have"

T["load"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua(FAKE, { child.home .. "/fake-plugin" })
    end,
  },
})

T["load"]["a failure is tried again on the next load"] = function()
  child.lua("vim.opt.runtimepath:prepend(_G.fake_dir)")
  local got = child.lua([[
    local codediff = require("duet.review.render.codediff")
    local first = { codediff.load() }
    local usable = { codediff.usable() }
    _G.lib_ok = true
    local second = { codediff.load() }
    return { first, usable, second, { codediff.usable() }, _G.diff_loads }
  ]])
  eq(got, { { false, NO_LIBRARY }, { false, NO_LIBRARY }, { true }, { true }, 2 })
end

T["load"]["a library to install: not loaded (codediff's installer would block), and auto is native"] = function()
  child.lua("vim.opt.runtimepath:prepend(_G.fake_dir)")
  child.lua("_G.needs_update = true; _G.lib_ok = true")
  child.lua("require('duet').setup({ review = { renderer = 'auto' } })")
  eq(
    child.lua("return { { require('duet.review.render.codediff').load() }, _G.diff_loads or 0 }"),
    { { false, NEEDS_INSTALL }, 0 }
  )
  eq(child.lua("return { require('duet.review.render').active() }"), {
    "native",
    'review.renderer is "auto" and ' .. NEEDS_INSTALL,
  })
  eq(child.lua("return _G.resolve()"), { "native", vim.NIL, "native" })
  -- Checked once: the verdict is kept for the next reviews (on Linux the check runs ldconfig).
  eq(child.lua("return _G.update_checks"), 1)
  -- Installed: the reviews still do not check, until :checkhealth duet; then the next loads it.
  child.lua("_G.needs_update = false")
  eq(child.lua("return { require('duet.review.render.codediff').load() }"), { false, NEEDS_INSTALL })
  eq(child.lua("return _G.update_checks"), 1)
  child.cmd("checkhealth duet")
  child.cmd("bwipeout!")
  eq(child.lua("return { require('duet.review.render.codediff').load() }"), { true })
  eq(child.lua("return { require('duet.review.render').active() }"), {
    "codediff",
    'review.renderer is "auto" and codediff.nvim is installed',
  })
end

T["load"]["codediff's modules load with $VSCODE_DIFF_NO_AUTO_INSTALL set, put back after"] = function()
  child.lua("vim.opt.runtimepath:prepend(_G.fake_dir)")
  child.lua("_G.lib_ok = true")
  eq(
    child.lua([[
      vim.env.VSCODE_DIFF_NO_AUTO_INSTALL = nil
      local unset = { require("duet.review.render.codediff").load() }
      local after_unset = vim.env.VSCODE_DIFF_NO_AUTO_INSTALL or vim.NIL
      package.loaded["duet.review.render.codediff"] = nil
      package.loaded["codediff.core.diff"] = nil
      vim.env.VSCODE_DIFF_NO_AUTO_INSTALL = "0"
      local set = { require("duet.review.render.codediff").load() }
      return { unset, after_unset, set, vim.env.VSCODE_DIFF_NO_AUTO_INSTALL, _G.auto_env }
    ]]),
    { { true }, vim.NIL, { true }, "0", "1" }
  )
end

T["load"]["health: a failed load or a library to install is an error with codediff, native with auto"] = function()
  child.lua("vim.opt.runtimepath:prepend(_G.fake_dir)")
  local function report()
    child.cmd("checkhealth duet")
    local text = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    child.cmd("bwipeout!")
    return text
  end
  local function expect(text, want)
    if not text:find(want, 1, true) then
      error(("the report does not have %q:\n%s"):format(want, text), 2)
    end
  end
  child.lua("require('duet').setup({ review = { renderer = 'codediff' } })")
  child.lua("require('duet.review.render.codediff').load()")
  expect(report(), 'ERROR renderer: codediff, not available (review.renderer is "codediff", but ' .. NO_LIBRARY .. ")")
  child.lua("require('duet').setup({ review = { renderer = 'auto' } })")
  expect(report(), 'OK renderer: native (review.renderer is "auto" and ' .. NO_LIBRARY .. ")")
  child.lua("_G.needs_update = true")
  expect(report(), 'OK renderer: native (review.renderer is "auto" and ' .. NEEDS_INSTALL .. ")")
end

T["load"]["a lazy-loaded codediff.nvim is installed: requiring one of its modules loads it"] = function()
  local got = child.lua([[
    -- What lazy.nvim's loader does: the plugin goes on 'runtimepath' once one of its modules
    -- is required.
    table.insert(package.loaders, 2, function(name)
      if name:find("^codediff%.") and not vim.o.runtimepath:find(_G.fake_dir, 1, true) then
        vim.opt.runtimepath:prepend(_G.fake_dir)
      end
      return "\n\tnot the lazy loader's"
    end)
    return { require("duet.review.render.codediff").installed() }
  ]])
  eq(got, { true })
end

T["load"]["without LuaJIT's ffi: not installed, and auto is native"] = function()
  child.lua("vim.opt.runtimepath:prepend(_G.fake_dir)")
  child.lua("package.loaded.ffi = nil; package.preload.ffi = nil")
  child.lua("require('duet').setup({ review = { renderer = 'auto' } })")
  eq(child.lua("return { require('duet.review.render.codediff').installed() }"), { false, NO_FFI })
  eq(child.lua("return { require('duet.review.render').active() }"), {
    "native",
    'review.renderer is "auto" and ' .. NO_FFI,
  })
  eq(child.lua("return _G.resolve()"), { "native", vim.NIL, "native" })
end

---A codediff change: original lines [o1, o2), modified [m1, m2).
local function change(o1, o2, m1, m2)
  return { original = { start_line = o1, end_line = o2 }, modified = { start_line = m1, end_line = m2 } }
end

T["hunks"] = MiniTest.new_set({
  parametrize = {
    { "no changes", {}, {} },
    { "a changed line", { change(2, 3, 2, 3) }, { { 2, 1, 2, 1 } } },
    { "a line added after line 5", { change(6, 6, 6, 7) }, { { 5, 0, 6, 1 } } },
    { "a line added at the top", { change(1, 1, 1, 2) }, { { 0, 0, 1, 1 } } },
    { "two lines removed", { change(2, 4, 2, 2) }, { { 2, 2, 1, 0 } } },
    { "a deleted file", { change(1, 3, 1, 1) }, { { 1, 2, 0, 0 } } },
    {
      "two changes",
      { change(2, 3, 2, 3), change(6, 6, 6, 7) },
      { { 2, 1, 2, 1 }, { 5, 0, 6, 1 } },
    },
  },
})

T["hunks"]["%s: the hunks of vim.diff()"] = function(_, changes, want)
  eq(require("duet.review.render.codediff").hunks(changes), want)
end

return T
