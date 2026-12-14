-- Tests of the key overlay (issue #242), duet.review.overlay, in a child Neovim: the overlay
-- alone on a buffer (holders, what a key runs, the buffer's own mappings put back, <LocalLeader>),
-- and through a review view on the file's own buffer of a fixture repository: the user's
-- mappings are what they were once the review closes, by `q` and by `:tabclose`.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

---@param root string
---@param path string
---@param content string
local function write(root, path, content)
  local f = assert(io.open(vim.fs.joinpath(root, path), "wb"))
  f:write(content)
  f:close()
end

local function git(root, ...)
  return h.run({ "git", "-c", "commit.gpgsign=false", ... }, root)
end

-- Commit: work.lua (x y z). Worktree: y becomes Y (uncommitted), so `{}` lists work.lua, shown
-- on the new side as the file's own buffer.
local function fixture()
  local root = h.tmp_git_repo()
  git(root, "symbolic-ref", "HEAD", "refs/heads/main")
  write(root, "work.lua", "x\ny\nz\n")
  git(root, "add", "-A")
  git(root, "commit", "-q", "-m", "initial")
  write(root, "work.lua", "x\nY\nz\n")
  return root
end

-- In the child: `_G.new_overlay()` makes an overlay of <Tab> and <LocalLeader>a in `_G.o`
-- whose `pick` gives `_G.picked` (a holder or nil) and whose `run` records in `_G.runs`;
-- `_G.map(lhs)` is the buffer's own mapping of `lhs` in Normal mode as a maparg() dict, nil
-- without one. `_G.open()` opens the review of the uncommitted changes in `_G.v` and waits for
-- its file.
local PRELUDE = [[
  local root = ...
  vim.cmd.cd(root)
  _G.ui = require("duet.review.ui")
  _G.runs = {}
  _G.new_overlay = function()
    _G.o = require("duet.review.overlay").Overlay.new({
      keys = {
        { mode = "n", lhs = "<Tab>", desc = "tab" },
        { mode = "n", lhs = "<LocalLeader>a", desc = "annotate" },
      },
      pick = function(holders, key)
        if _G.picked and holders[_G.picked] then
          return _G.picked
        end
        return nil
      end,
      run = function(holder, key)
        table.insert(_G.runs, holder .. " " .. key.desc)
      end,
    })
  end
  _G.map = function(lhs)
    local map = vim.fn.maparg(lhs, "n", false, true)
    if map.buffer ~= 1 then
      return nil
    end
    map.callback = nil
    return map
  end
  local source = require("duet.review.source")
  _G.open = function()
    local spec = {}
    local src = assert(source.wait(function(cb)
      source.resolve(spec, cb)
    end))
    _G.v = assert(_G.open_view(src, { spec = spec }))
    assert(_G.wait(function()
      return _G.v.shown ~= nil
    end), "no file shown")
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      rh.install(child)
      child.lua(PRELUDE, { fixture() })
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["overlay"] = MiniTest.new_set()

T["overlay"]["replaces the buffer's own mapping while held and puts it back after"] = function()
  child.lua([[
    vim.cmd("nnoremap <buffer> <Tab> <Cmd>let g:mine = get(g:, 'mine', 0) + 1<CR>")
    _G.before = _G.map("<Tab>")
    _G.new_overlay()
    _G.o:hold(vim.api.nvim_get_current_buf(), "a")
  ]])
  eq(child.lua("return { _G.map('<Tab>').desc, _G.o:holds(vim.api.nvim_get_current_buf(), 'a') }"), {
    "duet: tab",
    true,
  })
  -- Not picked: the buffer's own mapping runs.
  child.type_keys("<Tab>")
  eq(child.lua("return { vim.g.mine, _G.runs }"), { 1, {} })
  -- Picked: the overlay's key runs for the holder.
  child.lua("_G.picked = 'a'")
  child.type_keys("<Tab>")
  eq(child.lua("return { vim.g.mine, _G.runs }"), { 1, { "a tab" } })
  child.lua("_G.o:release(vim.api.nvim_get_current_buf(), 'a')")
  eq(child.lua("return { vim.deep_equal(_G.map('<Tab>'), _G.before), _G.o:holds(0, 'a') }"), { true, false })
  child.type_keys("<Tab>")
  eq(child.lua("return { vim.g.mine, #_G.runs }"), { 2, 1 })
end

T["overlay"]["not picked, a key runs the global mapping, else the key itself, with the count"] = function()
  child.lua([[
    vim.keymap.set("n", "<Tab>", function() _G.global_tab = vim.v.count1 end)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three", "four" })
    vim.g.maplocalleader = "j"
    _G.new_overlay()
    _G.o:hold(vim.api.nvim_get_current_buf(), "a")
  ]])
  child.type_keys("3<Tab>")
  eq(child.lua("return { _G.global_tab, _G.runs }"), { 3, {} })
  -- ja has no other mapping: the keys themselves, with the count: 2j (down two lines), then a.
  child.type_keys("2ja", "x", "<Esc>")
  eq(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "one", "two", "txhree", "four" })
end

T["overlay"]["with two holders, the buffer's mappings come back once both let go"] = function()
  child.lua([[
    vim.cmd("nnoremap <buffer> <Tab> <Cmd>let g:mine = 1<CR>")
    _G.before = _G.map("<Tab>")
    _G.new_overlay()
    _G.buf = vim.api.nvim_get_current_buf()
    _G.o:hold(_G.buf, "a")
    _G.o:hold(_G.buf, "b")
    _G.o:release(_G.buf, "a")
  ]])
  eq(child.lua("return { _G.map('<Tab>').desc, _G.o:holds(_G.buf, 'a'), _G.o:holds(_G.buf, 'b') }"), {
    "duet: tab",
    false,
    true,
  })
  child.lua("_G.picked = 'b'")
  child.type_keys("<Tab>")
  eq(child.lua("return _G.runs"), { "b tab" })
  child.lua("_G.o:release_all('b')")
  eq(child.lua("return vim.deep_equal(_G.map('<Tab>'), _G.before)"), true)
end

T["overlay"]["<LocalLeader> is resolved when the buffer is first held and deleted as mapped"] = function()
  child.lua([[
    vim.g.maplocalleader = ","
    _G.new_overlay()
    _G.buf = vim.api.nvim_get_current_buf()
    _G.o:hold(_G.buf, "a")
    vim.g.maplocalleader = ";"
  ]])
  eq(child.lua("return { _G.map(',a') ~= nil, _G.map(';a') == nil }"), { true, true })
  child.lua("_G.o:release(_G.buf, 'a')")
  eq(child.lua("return { _G.map(',a') == nil, _G.map(';a') == nil, _G.map('<Tab>') == nil }"), { true, true, true })
end

T["overlay"]["keys given by a function are read each time a buffer is first held"] = function()
  child.lua([[
    _G.keys = { { mode = "n", lhs = "<Tab>", desc = "tab" } }
    _G.o = require("duet.review.overlay").Overlay.new({
      keys = function()
        return _G.keys
      end,
      pick = function()
        return nil
      end,
      run = function() end,
    })
    _G.first = vim.api.nvim_get_current_buf()
    _G.second = vim.api.nvim_create_buf(true, false)
    _G.o:hold(_G.first, "a")
    _G.keys = { { mode = "n", lhs = "gX", desc = "gx" } }
    _G.o:hold(_G.second, "a")
    -- Held again: the first buffer keeps the keys it was mapped with.
    _G.o:hold(_G.first, "b")
  ]])
  local function maps(buf)
    return child.lua(
      [[return vim.api.nvim_buf_call(_G[...], function()
        return { _G.map("<Tab>") ~= nil, _G.map("gX") ~= nil }
      end)]],
      { buf }
    )
  end
  eq(maps("first"), { true, false })
  eq(maps("second"), { false, true })
  child.lua("_G.o:release_all('a'); _G.o:release_all('b')")
  eq(maps("first"), { false, false })
  eq(maps("second"), { false, false })
end

T["overlay"]["a key mapped on the buffer while held (an LSP's, on attach) stays after the release"] = function()
  child.lua([[
    vim.cmd("nnoremap <buffer> <Tab> <Cmd>let g:mine = 1<CR>")
    _G.new_overlay()
    _G.buf = vim.api.nvim_get_current_buf()
    _G.o:hold(_G.buf, "a")
    vim.keymap.set("n", "<Tab>", function() end, { buffer = _G.buf, desc = "lsp: next" })
    _G.o:release(_G.buf, "a")
  ]])
  -- The newer mapping stays, not the one saved before the hold.
  eq(child.lua("return _G.map('<Tab>') and _G.map('<Tab>').desc"), "lsp: next")
end

T["overlay"]["a key that cannot be mapped leaves the buffer as it was"] = function()
  -- The third key's empty lhs makes vim.keymap.set throw after <Tab> and ,a are set.
  child.lua([[
    vim.g.maplocalleader = ","
    vim.cmd("nnoremap <buffer> <Tab> <Cmd>let g:tab = 1<CR>")
    _G.before = _G.map("<Tab>")
    _G.buf = vim.api.nvim_get_current_buf()
    _G.o = require("duet.review.overlay").Overlay.new({
      keys = {
        { mode = "n", lhs = "<Tab>", desc = "tab" },
        { mode = "n", lhs = "<LocalLeader>a", desc = "annotate" },
        { mode = "n", lhs = "", desc = "bad" },
      },
      pick = function()
        return "a"
      end,
      run = function() end,
    })
    local ok, err = pcall(_G.o.hold, _G.o, _G.buf, "a")
    _G.result = { ok = ok, err = tostring(err):find("Invalid (empty) LHS", 1, true) ~= nil }
  ]])
  eq(child.lua("return _G.result"), { ok = false, err = true })
  eq(
    child.lua([[return {
      tab = vim.deep_equal(_G.map("<Tab>"), _G.before),
      la = _G.map(",a") == nil,
      held = _G.o:holds(_G.buf, "a"),
    }]]),
    { tab = true, la = true, held = false }
  )
  -- Nothing is held, so a release leaves the buffer's mapping alone.
  child.lua("_G.o:release(_G.buf, 'a')")
  eq(child.lua("return vim.deep_equal(_G.map('<Tab>'), _G.before)"), true)
end

T["review"] = MiniTest.new_set()

-- The user's mappings on work.lua: a buffer-local <Tab> and <LocalLeader>a, a global <S-Tab>.
local USER_MAPS = [[
  vim.g.maplocalleader = ","
  vim.cmd.edit("work.lua")
  vim.cmd("nnoremap <buffer> <Tab> <Cmd>let g:tab = get(g:, 'tab', 0) + 1<CR>")
  vim.cmd("nnoremap <buffer> <LocalLeader>a <Cmd>let g:la = get(g:, 'la', 0) + 1<CR>")
  vim.cmd("nnoremap <S-Tab> <Cmd>let g:stab = get(g:, 'stab', 0) + 1<CR>")
  _G.before = { tab = _G.map("<Tab>"), la = _G.map(",a") }
  _G.open()
  -- The review holds work.lua: its keys replace the user's there.
  _G.held = vim.api.nvim_buf_call(vim.fn.bufnr("work.lua"), function()
    return { tab = _G.map("<Tab>").desc, stab = _G.map("<S-Tab>").desc, la = _G.map(",a").desc }
  end)
]]

---After the review closed: the user's mappings on work.lua are as before and run.
local function expect_restored()
  eq(child.lua("return _G.ui.current()"), vim.NIL)
  child.lua("vim.cmd.edit('work.lua')")
  eq(
    child.lua([[return {
      tab = vim.deep_equal(_G.map("<Tab>"), _G.before.tab),
      la = vim.deep_equal(_G.map(",a"), _G.before.la),
      stab = _G.map("<S-Tab>") == nil,
    }]]),
    { tab = true, la = true, stab = true }
  )
  child.type_keys("<Tab>", ",a", "<S-Tab>")
  eq(child.lua("return { vim.g.tab, vim.g.la, vim.g.stab }"), { 1, 1, 1 })
end

T["review"]["the user's mappings on the file's buffer come back after q"] = function()
  child.lua(USER_MAPS)
  eq(child.lua("return _G.held"), {
    tab = "duet: next file, in the review's tab",
    stab = "duet: previous file, in the review's tab",
    la = "duet: annotate the line, in the review's tab",
  })
  -- The focus is on the panel, where q closes the review.
  child.type_keys("q")
  expect_restored()
end

T["review"]["an explanation's step key on the file's buffer is what it was in a review without one"] = function()
  child.lua([[
    vim.keymap.set("n", "]s", function()
      vim.g.next_spell = (vim.g.next_spell or 0) + 1
    end)
    _G.open()
    vim.api.nvim_set_current_win(_G.v:windows().new)
    _G.held = _G.map("]s").desc
  ]])
  eq(
    child.lua("return { vim.fs.basename(vim.fn.bufname()), _G.held }"),
    { "work.lua", "duet: the review's ]s, in the review's tab" }
  )
  child.type_keys("]s")
  eq(child.lua("return vim.g.next_spell"), 1)
end

T["review"]["the user's mappings on the file's buffer come back after :tabclose"] = function()
  child.lua(USER_MAPS)
  eq(child.lua("return _G.held.tab"), "duet: next file, in the review's tab")
  child.cmd("tabclose")
  expect_restored()
end

return T
