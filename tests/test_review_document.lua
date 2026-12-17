-- Unit and integration tests of the document review (issue #22): duet.review.document (the
-- check, the source, reading a file), the document renderer, and a review session of a
-- document in a child Neovim: its buffer and window, the annotation keys and what q, Q and O do
-- with them. `:Duet annotate` and the agent's `review_document` are in
-- tests/e2e/test_review_document.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: `_G.open(doc?, opts?)` opens a session of a document (by default `plan.md`, five
-- lines) in `_G.s` (on_submit records its calls in `_G.calls` and returns true), and waits until
-- it shows the document.
local PRELUDE = [[
  _G.session = require("duet.review.session")
  _G.calls = {}
  _G.LINES = { "# Plan", "step one", "step two", "step three", "done" }
  _G.open = function(doc, opts)
    _G.s = assert(_G.session.ReviewSession.new(vim.tbl_extend("force", {
      document = doc or { title = "plan.md", lines = _G.LINES },
      on_submit = function(text, annotations, info)
        table.insert(_G.calls, { text = text, n = #annotations, final = info.final })
        return true
      end,
    }, opts or {})))
    assert(_G.wait(function()
      return _G.s.view.shown ~= nil
    end), "no document shown")
    _G.s.view.store:clear()
  end
  -- The review's windows and buffers, as data.
  _G.layout = function()
    local view = _G.s.view
    local wins = view.renderer:windows()
    local buf = vim.api.nvim_win_get_buf(wins.new)
    return {
      old = wins.old or false,
      current = vim.api.nvim_get_current_win() == wins.new,
      name = vim.api.nvim_buf_get_name(buf),
      filetype = vim.bo[buf].filetype,
      modifiable = vim.bo[buf].modifiable,
      readonly = vim.bo[buf].readonly,
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      panel = view:panel_window() or false,
      header = view:header_window() ~= nil,
      windows = #vim.api.nvim_tabpage_list_wins(0),
    }
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE)
    end,
    post_case = function()
      child.stop()
    end,
  },
})

-- duet.review.document ---------------------------------------------------------------------

T["check()"] = MiniTest.new_set({
  parametrize = {
    { "a document", { title = "plan.md", lines = { "a" } }, vim.NIL },
    { "no lines", { title = "plan.md", lines = {} }, vim.NIL },
    { "not a table", "plan", "document: must be a table" },
    { "no title", { lines = {} }, "document: title must be a non-empty string" },
    { "a blank title", { title = "  ", lines = {} }, "document: title must be a non-empty string" },
    { "a title of two lines", { title = "a\nb", lines = {} }, "document: title must be one line" },
    { "no lines field", { title = "t" }, "document: lines must be a list of strings" },
    { "a line not a string", { title = "t", lines = { 1 } }, "document: lines must be a list of strings" },
    { "lines not a list", { title = "t", lines = { a = "x" } }, "document: lines must be a list of strings" },
    {
      "an empty filetype",
      { title = "t", lines = {}, filetype = "" },
      "document: filetype must be a non-empty string",
    },
    { "an empty path", { title = "x", lines = {}, path = "" }, "document: path must be a non-empty string" },
  },
})

T["check()"]["%s"] = function(_, doc, want)
  eq(child.lua_get([[require("duet.review.document").check(...)]], { doc }), want)
end

T["source()"] = MiniTest.new_set()

T["source()"]["one file, the title, with no old lines; the scope follows the title and the text"] = function()
  local got = child.lua([[
    local document = require("duet.review.document")
    local wait = require("duet.review.source").wait
    local src = document.source({ title = "plan.md", lines = { "a", "b" }, root = "/r" })
    local files = wait(function(cb) src:files(cb) end)
    return {
      root = src.root,
      label = wait(function(cb) src:describe(cb) end).label,
      files = files,
      old = wait(function(cb) src:old_lines(files[1], cb) end),
      new = wait(function(cb) src:new_lines(files[1], cb) end),
      labels = { src:labels() },
      real = src:real_path(files[1]) or false,
      own = src:own_buffer(),
      same = src:scope() == document.source({ title = "plan.md", lines = { "a", "b" } }):scope(),
      other_text = src:scope() == document.source({ title = "plan.md", lines = { "a", "c" } }):scope(),
      other_title = src:scope() == document.source({ title = "spec.md", lines = { "a", "b" } }):scope(),
    }
  ]])
  eq(got, {
    root = "/r",
    label = "document: plan.md",
    files = { { path = "plan.md", status = "M", added = 0, removed = 0 } },
    old = {},
    new = { "a", "b" },
    labels = { "", "doc" },
    real = false,
    own = false,
    same = true,
    other_text = false,
    other_title = false,
  })
end

T["source()"]["the root defaults to the current tab's project"] = function()
  local got = child.lua([[
    return {
      require("duet.review.document").source({ title = "t", lines = {} }).root,
      require("duet.terminal").root(),
    }
  ]])
  eq(got[1], got[2])
end

T["filetype()"] = MiniTest.new_set({
  parametrize = {
    { "the document's own", { title = "plan.md", lines = {}, filetype = "text" }, "text" },
    { "the title's", { title = "notes.lua", lines = {} }, "lua" },
    { "markdown for a title without one", { title = "My plan", lines = { "a" } }, "markdown" },
  },
})

T["filetype()"]["%s"] = function(_, doc, want)
  eq(child.lua_get([[require("duet.review.document").filetype(...)]], { doc }), want)
end

T["read()"] = MiniTest.new_set()

T["read()"]["a file relative to the root or absolute, without a BOM and the CRs of a dos file"] = function()
  local root = child.home .. "/project"
  h.write_file(root, "plan.md", "# Plan\nstep\n")
  h.write_file(root, "dos.txt", "\239\187\191one\r\ntwo\r\n")
  h.write_file(root, "mixed.txt", "one\r\ntwo\n")
  local got = child.lua(
    [[
    local root = ...
    local read = require("duet.review.document").read
    return {
      { read("plan.md", root) },
      { read(root .. "/plan.md", "/elsewhere") },
      { read("dos.txt", root) },
      { read("mixed.txt", root) },
    }
  ]],
    { root }
  )
  local abs = vim.fs.normalize(root .. "/plan.md")
  eq(got, {
    { { "# Plan", "step" }, abs },
    { { "# Plan", "step" }, abs },
    { { "one", "two" }, vim.fs.normalize(root .. "/dos.txt") },
    -- Not every line ends in CRLF: the CR stays, as a buffer reads it.
    { { "one\r", "two" }, vim.fs.normalize(root .. "/mixed.txt") },
  })
end

T["read()"]["errors name the path, with the caller's prefix"] = function()
  local root = child.home .. "/project"
  vim.fn.mkdir(root .. "/dir", "p")
  local got = child.lua(
    [[
    local root = ...
    local read = require("duet.review.document").read
    return {
      select(2, read("nope.md", root)),
      select(2, read("dir", root, "annotate")),
      select(2, read("", root)),
    }
  ]],
    { root }
  )
  eq(got, {
    "document: no such file: " .. vim.fs.normalize(root .. "/nope.md"),
    ("annotate: %s is a directory, not a file"):format(vim.fs.normalize(root .. "/dir")),
    "document: path must be a non-empty string",
  })
end

-- A review session of a document ------------------------------------------------------------

T["session"] = MiniTest.new_set()

T["session"]["opens one read-only buffer duet://doc/<title>, markdown, with a header and no panel"] = function()
  child.lua("_G.open()")
  eq(child.lua("return _G.layout()"), {
    old = false,
    current = true,
    name = "duet://doc/plan.md",
    filetype = "markdown",
    modifiable = false,
    readonly = true,
    lines = { "# Plan", "step one", "step two", "step three", "done" },
    panel = false,
    header = true,
    -- The header and the document.
    windows = 2,
  })
  eq(
    child.lua_get("vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.s.view:header_window()), 0, 1, false)[1]"),
    "document: plan.md  ? help"
  )
  eq(child.lua_get("vim.api.nvim_win_get_cursor(0)"), { 1, 0 })
end

T["session"]["the filetype of the title, or the document's own; a second review gets (2)"] = function()
  child.lua([[_G.open({ title = "notes.lua", lines = { "local a = 1" } })]])
  eq(child.lua("return { _G.layout().name, _G.layout().filetype }"), { "duet://doc/notes.lua", "lua" })
  child.lua([[_G.first = _G.s; _G.open({ title = "notes.lua", lines = { "x" }, filetype = "text" })]])
  eq(child.lua("return { _G.layout().name, _G.layout().filetype }"), { "duet://doc/notes.lua (2)", "text" })
end

T["session"]["a bad document is an error, and nothing opens"] = function()
  eq(
    child.lua([[return { _G.session.ReviewSession.new({ document = { title = "" }, on_submit = function() end }) }]]),
    { vim.NIL, "review: document: title must be a non-empty string" }
  )
  eq(#child.api.nvim_list_tabpages(), 1)
end

---Type `keys` in the child, then wait until the annotation input is gone.
---@param ... string
local function annotate(...)
  child.type_keys(...)
  eq(
    h.wait(function()
      return child.lua_get(
        "vim.fn.bufexists('duet://review/annotation') == 0 or #vim.fn.win_findbuf(vim.fn.bufnr('duet://review/annotation')) == 0"
      )
    end),
    true
  )
end

T["session"]["a line, a range and the whole document: q hands them over as `## <title>:N ( )`"] = function()
  child.lua("_G.open()")
  annotate("2G", "a", "why one?", "<C-s>")
  annotate("3G", "V", "4G", "a", "merge these", "<C-s>")
  annotate("A", "too long", "<C-s>")
  -- Drawn under their lines, in the document's window.
  eq(child.lua_get("#vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, {}) > 0"), true)
  child.type_keys("q")
  eq(child.lua_get("_G.calls"), {
    {
      text = "## plan.md (file-level)\ntoo long\n\n## plan.md:2 ( )\nwhy one?\n\n## plan.md:3-4 ( )\nmerge these\n",
      n = 3,
      final = true,
    },
  })
  eq(child.lua_get("{ _G.s.closed, #vim.api.nvim_list_tabpages() }"), { true, 1 })
  -- The document's buffer is gone with the review.
  eq(child.lua_get("vim.fn.bufexists('duet://doc/plan.md')"), 0)
end

T["session"]["O hands them over and keeps reviewing; Q discards and closes"] = function()
  child.lua(
    "_G.open({ title = 'plan.md', lines = _G.LINES }); _G.s:on('discarded', function() _G.discarded = true end)"
  )
  annotate("5G", "a", "and then?", "<C-s>")
  child.type_keys("O")
  eq(child.lua_get("_G.calls"), { { text = "## plan.md:5 ( )\nand then?\n", n = 1, final = false } })
  eq(child.lua_get("{ _G.s.closed, _G.s.view.store:count() }"), { false, 0 })
  annotate("1G", "a", "title?", "<C-s>")
  child.lua("vim.ui.select = function(_, _, cb) cb('Discard') end")
  child.type_keys("Q")
  eq(child.lua_get("{ _G.s.closed, _G.discarded, #_G.calls, #vim.api.nvim_list_tabpages() }"), { true, true, 1, 1 })
end

T["session"]["the annotations of the same title and text come back; other text starts afresh"] = function()
  child.lua("_G.open()")
  annotate("2G", "a", "why one?", "<C-s>")
  child.lua("_G.s.view:close()")
  local count = [[
    local doc = ...
    _G.s = assert(_G.session.ReviewSession.new({ document = doc, on_submit = function() return true end }))
    assert(_G.wait(function() return _G.s.view.shown ~= nil end))
    local n = _G.s.view.store:count()
    _G.s.view:close()
    return n
  ]]
  eq(child.lua(count, { { title = "plan.md", lines = child.lua_get("_G.LINES") } }), 1)
  eq(child.lua(count, { { title = "plan.md", lines = { "# Plan", "changed" } } }), 0)
end

T["session"]["an empty document opens; a line cannot be annotated, the document can"] = function()
  child.lua([[_G.open({ title = "empty.md", lines = {} })]])
  child.type_keys("a")
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] review: no line here")
  annotate("A", "write something", "<C-s>")
  child.type_keys("q")
  eq(child.lua_get("_G.calls[1].text"), "## empty.md (file-level)\nwrite something\n")
end

T["session"]["a document window closed with :q opens again with R"] = MiniTest.new_set({
  parametrize = { { "alone" }, { "with a float open in the tab" } },
})

T["session"]["a document window closed with :q opens again with R"]["%s"] = function(case)
  child.lua("_G.open()")
  if case ~= "alone" then
    -- The tab's last window is a float: the window does not open next to it, and the header
    -- is not alone in its tab.
    child.lua([[
      vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
        relative = "editor", row = 5, col = 5, width = 20, height = 3,
      })
    ]])
  end
  child.lua("vim.api.nvim_set_current_win(_G.s.view.renderer:windows().new)")
  child.type_keys(":q<CR>")
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.s.view.renderer:windows().new)"), false)
  child.lua("vim.api.nvim_set_current_win(_G.s.view:header_window())")
  child.type_keys("R")
  eq(
    h.wait(function()
      return child.lua_get("vim.api.nvim_win_is_valid(_G.s.view.renderer:windows().new)")
        and child.lua_get("vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.s.view.renderer:windows().new))")
          == "duet://doc/plan.md"
    end),
    true
  )
  -- Below the header, with the rest of the tab: the command line keeps its height.
  eq(child.lua_get("require('duet.util').is_float(_G.s.view.renderer:windows().new)"), false)
  eq(child.lua_get("vim.o.cmdheight"), 1)
  eq(child.lua_get("vim.api.nvim_win_get_height(_G.s.view.renderer:windows().new) > 5"), true)
  eq(child.lua_get("vim.api.nvim_win_get_height(_G.s.view:header_window())"), 1)
end

return T
