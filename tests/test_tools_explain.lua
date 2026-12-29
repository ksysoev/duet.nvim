-- Integration tests of the explain tool (issue #339) through the broker (submit, then poll)
-- in a child Neovim, with no agent on the other end: a fake agent (`cat`) runs in the terminal so
-- the calls come from a real session. Its errors (shape and diff), its answers, the one review
-- per session it shares with request_review, and its view: the outline, the description, the
-- range highlight and the help. The user's walk through it, with keys, is in
-- tests/e2e/test_explain.lua; the model's rules in tests/test_explain_model.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local rh = dofile("tests/review_ui_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a git project whose zeta.lua (z1 z2 z3) and alpha.lua (a1 a2) have uncommitted
-- changes and ctx.lua (c1 c2 c3) none, a session of the fake agent in `_G.s`,
-- `_G.call(tool, args)`, which submits from it and waits for the result, `_G.walk(args?)`, which
-- submits an explanation (default `_G.WALK`) and waits for its review to show a file (returning
-- the request id), and `_G.poll_of(id)`.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  _G.project = vim.fs.normalize(vim.uv.fs_realpath(project))
  h.git_repo({
    {
      files = {
        ["zeta.lua"] = { "z1", "z2", "z3" },
        ["alpha.lua"] = { "a1", "a2" },
        ["ctx.lua"] = { "c1", "c2", "c3" },
      },
      message = "initial",
    },
    { files = { ["zeta.lua"] = { "z1", "Z2", "Z3" }, ["alpha.lua"] = { "A1", "a2" } } },
  }, { root = _G.project })
  h.fake_agent({ script = "cat" })
  require("duet").setup({ agent = "fake", review = { key_guard_ms = 0 } })
  _G.s = assert(require("duet.terminal").open())
  _G.WALK = {
    title = "Rename",
    overview = "Upper-cased lines.",
    groups = {
      {
        title = "Zeta",
        steps = {
          { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 },
          { title = "Why", body = "Because." },
        },
      },
      { title = "Alpha", steps = { { title = "Old a1", body = "Was a1.", file = "alpha.lua", side = "old", line = 1 } } },
    },
  }
  _G.call = function(tool, args, session_id)
    local broker = require("duet.broker")
    local id = assert(broker.submit(session_id or _G.s.id, tool, args or vim.NIL))
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
  _G.walk = function(args)
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(_G.s.id, "explain", args or _G.WALK))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      -- A file shown, or the overview's page in its place (#777).
      return review ~= nil
        and review ~= before
        and review.view.files ~= nil
        and (review.view.shown ~= nil or review.view:page_shown())
    end), "no review")
    return id
  end
  _G.poll_of = function(id)
    local poll
    assert(_G.wait(function()
      poll = require("duet.broker").poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
  -- The range marks in `buf`: `{ first, last, group }` each (1-based, the lines it is on), from
  -- the namespaces of every explanation's range ("duet.explain.range.<n>"): a mark's hl_group
  -- up to its end (exclusive, at column 0), its number_hl_group to its end row, and its sign to
  -- its end row as `"<sign> <sign_hl_group>"`.
  _G.ranges = function(buf)
    local out = {}
    for name, ns in pairs(vim.api.nvim_get_namespaces()) do
      if vim.startswith(name, "duet.explain.range.") then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          local d = mark[4]
          if d.number_hl_group then
            out[#out + 1] = { mark[2] + 1, d.end_row + 1, d.number_hl_group }
          elseif d.sign_text then
            out[#out + 1] = { mark[2] + 1, d.end_row + 1, vim.trim(d.sign_text) .. " " .. d.sign_hl_group }
          else
            out[#out + 1] = { mark[2] + 1, d.end_row, d.hl_group }
          end
        end
      end
    end
    table.sort(out, function(a, b)
      return a[1] ~= b[1] and a[1] < b[1] or a[1] == b[1] and a[3] < b[3]
    end)
    return out
  end
  -- The lines of the range highlight in the buffer of the review's window `which`.
  _G.highlighted = function(which)
    local view = require("duet.review.ui").current()
    return _G.ranges(vim.api.nvim_win_get_buf(view:windows()[which]))
  end
  _G.panel = function()
    local view = require("duet.review.ui").current()
    return vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
  end
  -- The lines of the explanation's page the review's diff area shows ({} without one): the
  -- overview's and a text step's text (#745), in place of a file (#777).
  _G.page_lines = function()
    local view = require("duet.review.ui").current()
    local win = view and view:windows().new
    local buf = win and vim.api.nvim_win_get_buf(win)
    if buf and vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
      return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
    return {}
  end
  -- The label of the panel's current entry (its `>` and marks dropped): where the explanation
  -- is. A step on code has no description (#545).
  _G.current = function()
    for _, line in ipairs(_G.panel()) do
      if vim.startswith(line, ">") then
        return (line:gsub("^>[ \u{EAB2}]*", ""))
      end
    end
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      rh.install(child)
      child.lua(PRELUDE, { child.home .. "/project" })
    end,
    post_case = child.stop,
  },
})

---The marks of a range from `first` to `last` as `_G.ranges` gives them: the text's (empty by
---default) and, on the same lines, the line numbers' with `numbers`, else the sign-column bar's
---(the child's windows have no line numbers by default).
---@param first integer
---@param last integer
---@param numbers? boolean
---@return table[]
local function range(first, last, numbers)
  return {
    { first, last, "DuetExplainRangeLine" },
    { first, last, numbers and "DuetExplainRangeNr" or "▎ DuetExplainRangeNr" },
  }
end

---`_G.WALK` with the first step of the first group's fields replaced by `patch`.
---@param patch table
---@return string lua code that gives the arguments
local function patched(patch)
  return ("(function() local w = vim.deepcopy(_G.WALK); w.groups[1].steps[1] = vim.tbl_extend('force', w.groups[1].steps[1], %s); return w end)()"):format(
    vim.inspect(patch)
  )
end

-- Why the worktree has no nope.lua, as a read of it fails ({project}: the project's path).
local NO_FILE = "ENOENT: no such file or directory: {project}/nope.lua)"

T["errors"] = MiniTest.new_set({
  parametrize = {
    { "a missing title", "{ overview = '', groups = _G.WALK.groups }", "explain: missing title" },
    {
      "an empty group",
      "{ title = 't', overview = '', groups = { { title = 'g', steps = {} } } }",
      "explain: group 1: no steps",
    },
    {
      "a bad base",
      "{ base = 1, title = 't', overview = '', groups = _G.WALK.groups }",
      "explain: base must be a string",
    },
    {
      "a read_only that is a string",
      "{ read_only = 'yes', title = 't', overview = '', groups = _G.WALK.groups }",
      "explain: read_only must be a boolean",
    },
    {
      "a read_only that is a number",
      "{ read_only = 1, title = 't', overview = '', groups = _G.WALK.groups }",
      "explain: read_only must be a boolean",
    },
    {
      "a file in neither the diff nor the reviewed version",
      patched({ file = "nope.lua" }),
      "explain: group 1 step 1: nope.lua is in neither the diff nor the reviewed version (read nope.lua: " .. NO_FILE,
    },
    {
      "lines past the end of a context file",
      patched({ file = "ctx.lua", line = 2, end_line = 5 }),
      "explain: group 1 step 1: ctx.lua:2-5 is past the end (3 lines)",
    },
    {
      "the old side of a context file",
      patched({ file = "ctx.lua", side = "old" }),
      "explain: group 1 step 1: ctx.lua is not in the diff: a context step shows its new side only",
    },
    {
      "a path outside the repository",
      patched({ file = "../outside.lua" }),
      "explain: group 1 step 1: ../outside.lua is not in the repository",
    },
    {
      "a file of git's own, and its directory",
      "(function() local w = vim.deepcopy(_G.WALK); w.groups[1].steps[1].file = '.git/config'; "
        .. "w.groups[1].steps[2].file = '.git'; return w end)()",
      "explain: group 1 step 1: .git/config is in the repository's .git directory; "
        .. "group 1 step 2: .git is in the repository's .git directory",
    },
    {
      "lines past the end of the new side",
      patched({ line = 3, end_line = 7 }),
      "explain: group 1 step 1: zeta.lua:3-7 is past the end (3 lines)",
    },
    {
      "two steps that do not fit",
      "(function() local w = vim.deepcopy(_G.WALK); w.groups[1].steps[1].file = 'nope.lua'; "
        .. "w.groups[2].steps[1].line = 5; return w end)()",
      "explain: group 1 step 1: nope.lua is in neither the diff nor the reviewed version (read nope.lua: "
        .. NO_FILE
        .. "; "
        .. "group 2 step 1: alpha.lua:5 (old side) is past the end (2 lines)",
    },
  },
})

T["errors"]["%s"] = function(_, args, want)
  local project = child.lua_get("_G.project")
  want = want:gsub("{project}", function()
    return project
  end)
  local got = child.lua(([[
    local args = %s
    local first = _G.call("explain", args)
    return { first, #vim.api.nvim_list_tabpages(), _G.call("explain", args), require("duet.review.waiting").state() }
  ]]):format(args))
  -- Nothing opened, and the next call is not refused as a second one.
  eq(got, {
    { state = "error", result = want },
    1,
    { state = "error", result = want },
    { pending = {}, prompting = {} },
  })
end

T["a path relative to the project or absolute is the diff's"] = function()
  local got = child.lua([[
    local w = vim.deepcopy(_G.WALK)
    w.groups[1].steps[1].file = "./zeta.lua"
    w.groups[2].steps[1].file = _G.project .. "/alpha.lua"
    local id = _G.walk(w)
    local view = require("duet.review.ui").current()
    -- The review opens on alpha.lua, the first file: the first step shows zeta.lua, the last
    -- one alpha.lua.
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return view.shown == "zeta.lua"
    end), "not on zeta.lua")
    view:extra_key("]s").run(view)
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return view.shown == "alpha.lua"
    end), "not on alpha.lua")
    require("duet.review.session").current():discard()
    return _G.poll_of(id)
  ]])
  eq(got, { state = "done", result = "The user closed the review without comments." })
end

T["a context step: its file listed after the changes, also after R; it covers no change"] = function()
  local got = child.lua([[
    -- The step on zeta.lua's changes becomes one on ctx.lua, by its absolute path: zeta.lua's
    -- changes are not covered.
    local w = vim.deepcopy(_G.WALK)
    w.groups[1].steps[1] = { title = "The caller", body = "", file = _G.project .. "/ctx.lua", line = 2, end_line = 3 }
    local id = _G.walk(w)
    local view = require("duet.review.ui").current()
    local function files()
      return vim.tbl_map(function(file)
        return { file.path, file.context or false }
      end, view.files)
    end
    local got = { files = files(), panel = vim.list_slice(_G.panel(), 3) }
    local listed = view.files
    view:reload()
    assert(_G.wait(function()
      return view.files ~= listed and view.files ~= nil
    end), "not listed again")
    got.reloaded = files()
    require("duet.review.session").current():discard()
    _G.poll_of(id)
    return got
  ]])
  eq(got.files, { { "alpha.lua", false }, { "zeta.lua", false }, { "ctx.lua", true } })
  eq(got.reloaded, got.files)
  eq(got.panel, {
    "> Overview",
    "  1. Zeta",
    "    1.1 The caller [context]",
    "    1.2 Why",
    "  2. Alpha",
    "    2.1 Old a1",
    "  3. Not covered by the explanation",
    "    3.1 zeta.lua:2-3",
  })
end

T["a file no step has a line on that cannot be read is not covered; one a step has a line on fails"] = function()
  local got = child.lua([[
    -- alpha.lua's new side fails to read, as a file removed after the listing would.
    local source = require("duet.review.source")
    local resolve = source.resolve
    source.resolve = function(spec, cb)
      resolve(spec, function(src, err)
        if src then
          local new_lines = src.new_lines
          src.new_lines = function(self, file, done)
            if file.path == "alpha.lua" then
              vim.schedule(function()
                done(nil, "gone")
              end)
              return
            end
            new_lines(self, file, done)
          end
        end
        cb(src, err)
      end)
    end
    -- No step has a line on alpha.lua: the explanation opens, alpha.lua not covered.
    local w = vim.deepcopy(_G.WALK)
    w.groups[2].steps[1] = { title = "Text", body = "" }
    local id = _G.walk(w)
    local lines = _G.panel()
    require("duet.review.session").current():discard()
    _G.poll_of(id)
    -- _G.WALK has a step on alpha.lua:1: the call fails, naming it.
    return { vim.list_slice(lines, #lines - 1), _G.call("explain", _G.WALK) }
  ]])
  eq(got[1], { "  3. Not covered by the explanation", "    3.1 alpha.lua" })
  eq(got[2], { state = "error", result = "explain: alpha.lua: gone" })
end

T["q answers: annotations with questions, approval; Q and :tabclose answer closed"] = function()
  local got = child.lua([[
    local out = {}
    local id = _G.walk()
    local review = require("duet.review.session").current()
    assert(review.view.store:add({ file = "zeta.lua", side = "+", start_line = 2, text = "why Z2??" }))
    review:submit()
    out.annotated = _G.poll_of(id)
    id = _G.walk()
    require("duet.review.session").current():submit()
    out.approved = _G.poll_of(id)
    id = _G.walk()
    require("duet.review.session").current():discard()
    out.discarded = _G.poll_of(id)
    id = _G.walk()
    vim.cmd.tabclose()
    out.closed = _G.poll_of(id)
    return out
  ]])
  local questions = child.lua_get("require('duet.config').get().review.questions.instructions")
  eq(got.annotated, { state = "done", result = questions .. "\n\n## zeta.lua:2 (+)\nwhy Z2??\n" })
  eq(got.approved, { state = "done", result = "No annotations. The user approved the changes." })
  eq(got.discarded, { state = "done", result = "The user closed the review without comments." })
  eq(got.closed, { state = "done", result = "The user closed the review without comments." })
end

T["read_only: false and a stray purpose answer as without it; true words every answer read-only"] = function()
  local got = child.lua([[
    local out = {}
    -- A `purpose` (no longer an argument) is ignored, as any unknown argument.
    local cases = {
      no = {},
      ["false"] = { read_only = false },
      purpose = { purpose = "review" },
      ["true"] = { read_only = true },
    }
    for name, extra in pairs(cases) do
      local args = vim.tbl_extend("force", _G.WALK, extra)
      local id = _G.walk(args)
      local review = require("duet.review.session").current()
      assert(review.view.store:add({ file = "zeta.lua", side = "+", start_line = 2, text = "why Z2??" }))
      assert(review.view.store:add({ file = "zeta.lua", side = "+", start_line = 3, text = "Z3 is wrong" }))
      review:submit()
      local annotated = _G.poll_of(id)
      id = _G.walk(args)
      require("duet.review.session").current():submit()
      local approved = _G.poll_of(id)
      id = _G.walk(args)
      vim.cmd.tabclose()
      out[name] = { annotated, approved, _G.poll_of(id) }
    end
    return out
  ]])
  local questions = child.lua_get("require('duet.config').get().review.questions.instructions")
  local text = "## zeta.lua:2 (+)\nwhy Z2??\n\n## zeta.lua:3 (+)\nZ3 is wrong\n"
  local default = {
    { state = "done", result = questions .. "\n\n" .. text },
    { state = "done", result = "No annotations. The user approved the changes." },
    { state = "done", result = "The user closed the review without comments." },
  }
  eq(got.no, default)
  eq(got["false"], default)
  eq(got.purpose, default)
  local instructions = child.lua_get("require('duet.tools.explain').READ_ONLY_INSTRUCTIONS")
  eq(got["true"], {
    { state = "done", result = instructions .. "\n\n" .. text },
    {
      state = "done",
      result = "The user went through the changes and left no annotations. The changes are not yours to edit: "
        .. "leave the code as it is.",
    },
    { state = "done", result = "The user closed the explanation without comments. Do not edit the code it showed." },
  })
  -- Nothing of a PR review in any read_only answer.
  for _, answer in ipairs(got["true"]) do
    for _, word in ipairs({ "draft", "concern", "gh api" }) do
      eq(answer.result:find(word, 1, true), nil)
    end
  end
end

T["one review per session, with request_review"] = function()
  local got = child.lua([[
    local id = _G.walk()
    local out = { _G.call("explain"), _G.call("request_review") }
    require("duet.review.session").current():submit()
    out[3] = _G.poll_of(id)
    -- And the other way round.
    local before = require("duet.review.session").current()
    local rid = assert(require("duet.broker").submit(_G.s.id, "request_review", vim.NIL))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end))
    out[4] = _G.call("explain", _G.WALK)
    require("duet.review.session").current():submit()
    out[5] = _G.poll_of(rid).state
    return out
  ]])
  local busy = "a review is already open for this session; wait for the user to finish it"
  eq(got, {
    { state = "error", result = "explain: " .. busy },
    { state = "error", result = "request_review: " .. busy },
    { state = "done", result = "No annotations. The user approved the changes." },
    { state = "error", result = "explain: " .. busy },
    "done",
  })
end

T["the view: the outline and the overview, steps with their range highlighted, text steps without"] = function()
  child.lua("_G.walk()")
  local panel = child.lua_get("_G.panel()")
  -- The overview on its page (#745), no description in the panel.
  eq(vim.list_slice(panel, 1, 2), { "uncommitted changes", "? help" })
  eq(child.lua_get("_G.page_lines()"), { "# Overview", "", "Rename", "", "Upper-cased lines." })
  eq(vim.list_slice(panel, #panel - 5), {
    "> Overview",
    "  1. Zeta",
    "    1.1 The change",
    "    1.2 Why",
    "  2. Alpha",
    "    2.1 Old a1",
  })
  -- The first step: zeta.lua at lines 2-3 of the new side, highlighted.
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    h.wait(function()
      return #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  eq(child.lua_get("vim.api.nvim_win_get_cursor(require('duet.review.ui').current():windows().new)[1]"), 2)
  -- A step on code: the current entry, and no description (its note is in the diff).
  eq(child.lua_get("_G.current()"), "1.1 The change")
  eq(child.lua_get("vim.list_slice(_G.panel(), 1, 2)"), { "uncommitted changes", "? help" })
  -- A text step: its page in place of the file, the range gone with it.
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    child.lua_get([[{
      _G.highlighted("new"),
      _G.ranges(vim.fn.bufnr("zeta.lua")),
      _G.page_lines()[1],
      _G.page_lines()[3],
      require("duet.review.ui").current().shown or "none",
    }]]),
    { {}, {}, "# Why", "Group 1/2 · Step 2/2 · Zeta", "none" }
  )
  -- A step on the old side: alpha.lua's line 1 there.
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == "alpha.lua"
        and #child.lua_get("_G.highlighted('old')") > 0
    end),
    true
  )
  eq(child.lua_get("_G.highlighted('old')"), range(1, 1))
  -- Closed: the highlight goes from the buffer it is in.
  child.lua([[
    _G.old_buf = vim.api.nvim_win_get_buf(require("duet.review.ui").current():windows().old)
    require("duet.review.session").current():discard()
  ]])
  eq(child.lua_get([[vim.api.nvim_buf_is_valid(_G.old_buf) and #_G.ranges(_G.old_buf) or 0]]), 0)
end

T["a context step's range has the same marks; the next step takes them away"] = function()
  child.lua([[
    local w = vim.deepcopy(_G.WALK)
    w.groups[1].steps[1] = { title = "The caller", body = "", file = "ctx.lua", line = 2, end_line = 3 }
    _G.walk(w)
    local view = require("duet.review.ui").current()
    view:extra_key("]s").run(view)
  ]])
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == "ctx.lua"
        and #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  child.lua("_G.ctx_buf = vim.api.nvim_win_get_buf(require('duet.review.ui').current():windows().new)")
  -- The text step: its page in place of the file; the marks go (with the buffer, a context
  -- file's scratch one).
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(child.lua_get("#_G.page_lines() > 0"), true)
  eq(child.lua_get("vim.api.nvim_buf_is_valid(_G.ctx_buf) and _G.ranges(_G.ctx_buf) or {}"), {})
end

T["a file shown alone, added or deleted, has the same range marks"] = function()
  -- new.lua, untracked, alone in the new window;
  -- alpha.lua, deleted, alone in the old one.
  child.lua([[
    h.write_file(_G.project, "new.lua", { "n1", "n2", "n3" })
    os.remove(_G.project .. "/alpha.lua")
    _G.walk({
      title = "Alone",
      overview = "An added and a deleted file.",
      groups = {
        {
          title = "Files",
          steps = {
            { title = "Added", body = "", file = "new.lua", line = 1, end_line = 2 },
            { title = "Deleted", body = "", file = "alpha.lua", side = "old", line = 2 },
          },
        },
      },
    })
  ]])
  local function on(path, which)
    return h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == path
        and #child.lua_get("_G.highlighted(...)", { which }) > 0
    end)
  end
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(on("new.lua", "new"), true)
  eq(child.lua_get("require('duet.review.ui').current():windows().old"), vim.NIL)
  eq(child.lua_get("_G.highlighted('new')"), range(1, 2))
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(on("alpha.lua", "old"), true)
  eq(child.lua_get("require('duet.review.ui').current():windows().new"), vim.NIL)
  eq(child.lua_get("_G.highlighted('old')"), range(2, 2))
end

local HIGHLIGHT_CASES = {
  {
    "by default: nothing on the text, Visual's background on the line numbers and the bar; no background group",
    {},
    {
      line = { default = true },
      nr = "Visual",
      background = {},
    },
  },
  {
    "a user's definition of the text's group wins: an underline",
    { DuetExplainRangeLine = { underline = true } },
    {
      line = { underline = true },
      nr = "Visual",
      background = {},
    },
  },
  {
    "a user's definition of the line numbers' group wins",
    { DuetExplainRangeNr = { bold = true } },
    {
      line = { default = true },
      nr = { bold = true },
      background = {},
    },
  },
}

for _, case in ipairs(HIGHLIGHT_CASES) do
  local name, own, want = case[1], case[2], case[3]
  -- A user's definition comes before the explanation's (setup), or after a :colorscheme (which
  -- clears it), as a colorscheme's own does.
  for _, colorscheme in ipairs({ false, true }) do
    T["the range's highlight groups: " .. name .. (colorscheme and ", after :colorscheme" or "")] = function()
      local define = "for group, spec in pairs(...) do vim.api.nvim_set_hl(0, group, spec) end"
      child.lua(define, { own })
      child.lua("_G.walk()")
      child.lua("require('duet.review.ui').current():extra_key(']s').run()")
      eq(
        h.wait(function()
          return #child.lua_get("_G.highlighted('new')") > 0
        end),
        true
      )
      if colorscheme then
        child.cmd("colorscheme default")
        child.lua(define, { own })
      end
      eq(
        child.lua([[
          local out = {}
          for key, group in pairs({
            line = "DuetExplainRangeLine",
            nr = "DuetExplainRangeNr",
            -- Gone (#533): no group of duet's puts a background on the range's text.
            background = "DuetExplainRange",
          }) do
            out[key] = vim.api.nvim_get_hl(0, { name = group })
            -- The terminal attributes follow the GUI ones.
            out[key].cterm = nil
          end
          -- The line numbers' default: Visual's background, and Normal's text (the default
          -- colorscheme's Visual has none), the terminal's colours too.
          local visual = vim.api.nvim_get_hl(0, { name = "Visual", link = false })
          local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
          local nr = out.nr
          if
            nr.default
            and nr.bg == visual.bg
            and nr.fg == normal.fg
            and nr.ctermbg == visual.ctermbg
            and nr.ctermfg == (visual.ctermfg or normal.ctermfg)
          then
            out.nr = "Visual"
          end
          return out
        ]]),
        want
      )
    end
  end
end

---The attributes of the screen cells of the line numbers of lines 1 to 3 of the review's `which`
---window, one string a line (the number column only: the sign column has the step markers):
---`"="` where they are those of the same line's numbers in the other window. A screenshot numbers
---its attributes in the order they first appear on the screen, so the ids of two screenshots
---differ once anything above them does (the panel's description, the winbars, #528): the other
---window of the same screenshot is the reference.
---@param which "old"|"new"
---@return string[]
local function number_cells(which)
  child.cmd("redraw")
  local shot = child.get_screenshot()
  local function cells(window, line)
    local pos = child.lua(
      [[
      local win = require("duet.review.ui").current():windows()[...]
      local info = vim.fn.getwininfo(win)[1]
      local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
      local width = math.max(vim.wo[win].numberwidth, #tostring(count) + 1)
      local text = info.wincol + info.textoff
      return { row = vim.fn.screenpos(win, select(2, ...), 1).row, from = text - width, to = text - 1 }
    ]],
      { window, line }
    )
    return table.concat(vim.list_slice(shot.attr[pos.row], pos.from, pos.to))
  end
  local other = which == "old" and "new" or "old"
  local out = {}
  for line = 1, 3 do
    local here = cells(which, line)
    out[#out + 1] = here == cells(other, line) and "=" or here
  end
  return out
end

T["with 'number' on, the range's line numbers, changed lines too, and no others are highlighted"] = function()
  -- A colour of its own, so the numbers differ from any other.
  child.lua([[
    vim.api.nvim_set_hl(0, "DuetExplainRangeNr", { fg = "#ff0000", bg = "#00ff00" })
    vim.o.number = true
  ]])
  child.lua("_G.walk()")
  child.lua([[
    local view = require("duet.review.ui").current()
    -- The overview's page shows in place of a file (#777): zeta.lua, shown as from the panel.
    view:show("zeta.lua")
    assert(_G.wait(function()
      return view.shown == "zeta.lua"
    end), "zeta.lua not shown")
    for _, win in pairs(view:windows()) do
      vim.wo[win].number = true
    end
  ]])
  local before = number_cells("new")
  -- No range yet: the numbers are as the old window's.
  eq(before, { "=", "=", "=" })
  -- Lines 2 and 3 (Z2, Z3), both changed lines, are the range.
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    h.wait(function()
      return #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
  local marked = number_cells("new")
  eq(marked[1], before[1])
  eq({ marked[2] ~= before[2], marked[3] ~= before[3], marked[2] == marked[3] }, { true, true, true })
  -- The text step: its page in place of the file, which keeps no range.
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    h.wait(function()
      return #child.lua_get("_G.page_lines()") > 0
    end),
    true
  )
  eq(child.lua_get("_G.ranges(vim.fn.bufnr('zeta.lua'))"), {})
end

---The sign column of lines 1 to 3 of window `win` on the screen (two cells: 'signcolumn' is
---`yes:1` in the diff's windows), one string a line, the cells right before the line numbers, or
---the text without them.
---@param win integer
---@return string[]
local function sign_cells(win)
  child.cmd("redraw")
  return child.lua(
    [[
    local win = ...
    local buf = vim.api.nvim_win_get_buf(win)
    local width = 0
    if vim.wo[win].number or vim.wo[win].relativenumber then
      width = math.max(vim.wo[win].numberwidth, #tostring(vim.api.nvim_buf_line_count(buf)) + 1)
    end
    local out = {}
    for line = 1, 3 do
      local pos = vim.fn.screenpos(win, line, 1)
      local col = pos.col - width - 2
      out[#out + 1] = vim.fn.screenstring(pos.row, col) .. vim.fn.screenstring(pos.row, col + 1)
    end
    return out
  ]],
    { win }
  )
end

---Go to the first step (zeta.lua, lines 2-3 of the new side), once its range is marked.
local function first_step()
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(
    h.wait(function()
      return #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
end

-- The review's new window's 'number' and 'relativenumber' when the step is shown, and the mark
-- that gives: the line numbers with either on, else the bar.
local NUMBERS_CASES = {
  { "neither: the bar", { number = false, relativenumber = false }, false },
  { "'number': the line numbers", { number = true, relativenumber = false }, true },
  { "'relativenumber': the line numbers", { number = false, relativenumber = true }, true },
  { "both: the line numbers", { number = true, relativenumber = true }, true },
}

for _, case in ipairs(NUMBERS_CASES) do
  local name, options, numbers = case[1], case[2], case[3]
  T["the range's mark with " .. name] = function()
    child.lua("_G.walk()")
    child.lua(
      [[
      local win = require("duet.review.ui").current():windows().new
      for option, value in pairs(...) do
        vim.wo[win][option] = value
      end
    ]],
      { options }
    )
    first_step()
    eq(child.lua_get("_G.highlighted('new')"), range(2, 3, numbers))
    -- On the screen: the bar on lines 2 and 3 only (line 2's marker sign wins there, below), or no
    -- bar at all.
    local win = child.lua_get("require('duet.review.ui').current():windows().new")
    local cells = sign_cells(win)
    eq(cells[1], "  ")
    eq(cells[3], numbers and "  " or "▎ ")
  end
end

T["turning 'number' on and off in the review's window switches between the numbers and the bar"] = function()
  child.lua("_G.walk()")
  first_step()
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  local function set(command)
    child.lua(
      [[
      local command = ...
      local win = require("duet.review.ui").current():windows().new
      vim.api.nvim_win_call(win, function()
        vim.cmd(command)
      end)
    ]],
      { command }
    )
  end
  local function at()
    return child.lua_get([[{
      _G.current(),
      vim.api.nvim_win_get_cursor(require("duet.review.ui").current():windows().new)[1],
    }]])
  end
  local before = at()
  eq(before, { "1.1 The change", 2 })
  set("setlocal number")
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3, true))
  eq(at(), before)
  set("setlocal nonumber")
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  set("setlocal relativenumber")
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3, true))
  -- Through the API, from another window: the review window's own values are read.
  child.lua("vim.wo[require('duet.review.ui').current():windows().new].relativenumber = false")
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  -- 'number' set in another window only: the review's window still has none.
  child.lua([[
    local view = require("duet.review.ui").current()
    vim.api.nvim_win_call(view:windows().old, function()
      vim.cmd("setlocal number")
    end)
  ]])
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  eq(at(), before)
end

T["'number' set once the review's window shows another buffer marks nothing there"] = function()
  child.lua("_G.walk()")
  first_step()
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  local got = child.lua([[
    local win = require("duet.review.ui").current():windows().new
    local other = vim.api.nvim_create_buf(true, true)
    vim.api.nvim_buf_set_lines(other, 0, -1, false, { "o1", "o2", "o3" })
    vim.api.nvim_win_call(win, function()
      vim.cmd.buffer(other)
      vim.cmd("setlocal number")
    end)
    return _G.ranges(other)
  ]])
  eq(got, {})
end

T["the bar's sign is below a step marker's: line 2 shows the marker in a sign column of one sign"] = function()
  child.lua("_G.walk()")
  first_step()
  local win = child.lua_get("require('duet.review.ui').current():windows().new")
  eq(child.lua_get("vim.wo[...].signcolumn", { win }), "yes:1")
  local marker = child.lua_get("require('duet.config').get().review.explain.sign")
  eq(sign_cells(win), { "  ", marker .. " ", "▎ " })
end

T["the bar is in the review's window only, not in another window of the file's own buffer"] = function()
  child.lua("_G.walk()")
  first_step()
  local review = child.lua_get("require('duet.review.ui').current():windows().new")
  -- zeta.lua's own buffer (the review's new side), in another tab with a sign column.
  child.cmd("tabnew zeta.lua")
  child.cmd("setlocal signcolumn=yes:1 nonumber norelativenumber")
  local other = child.lua_get("vim.api.nvim_get_current_win()")
  eq(
    child.lua_get("vim.api.nvim_win_get_buf(...)", { other }),
    child.lua_get("vim.api.nvim_win_get_buf(...)", { review })
  )
  eq(sign_cells(other), { "  ", "  ", "  " })
  child.cmd("tabprevious")
  eq(sign_cells(review)[3], "▎ ")
end

T["the bar goes with the step: the text step, another file, the end"] = function()
  child.lua("_G.walk()")
  first_step()
  local win = child.lua_get("require('duet.review.ui').current():windows().new")
  eq(sign_cells(win)[3], "▎ ")
  -- The text step: its page in place of the file, no bar left in zeta.lua's buffer.
  child.lua("_G.zeta_buf = vim.api.nvim_win_get_buf(...)", { win })
  child.lua("require('duet.review.ui').current():extra_key(']s').run()")
  eq(child.lua_get("{ #_G.page_lines() > 0, _G.ranges(_G.zeta_buf) }"), { true, {} })
  -- Back on it, then another file (alpha.lua): no bar there, and none left in zeta.lua's buffer.
  child.lua("require('duet.review.ui').current():extra_key('[s').run()")
  eq(
    h.wait(function()
      return #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
  child.lua("_G.zeta_buf = vim.api.nvim_win_get_buf(require('duet.review.ui').current():windows().new)")
  child.lua([[
    local view = require("duet.review.ui").current()
    view:show("alpha.lua", "+", 1)
  ]])
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == "alpha.lua"
    end),
    true
  )
  eq(child.lua_get("{ _G.highlighted('new'), _G.ranges(_G.zeta_buf) }"), { {}, {} })
  -- Back on zeta.lua the bar is there again; the end takes it away.
  child.lua([[require("duet.review.ui").current():show("zeta.lua", "+", 2)]])
  eq(
    h.wait(function()
      return #child.lua_get("_G.highlighted('new')") > 0
    end),
    true
  )
  eq(child.lua_get("_G.highlighted('new')"), range(2, 3))
  child.lua("require('duet.review.session').current():discard()")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(_G.zeta_buf) and #_G.ranges(_G.zeta_buf) or 0"), 0)
end

T["<CR> on a group goes to its first step; on the overview, to the overview"] = function()
  child.lua("_G.walk()")
  child.lua([[
    local view = require("duet.review.ui").current()
    vim.api.nvim_set_current_win(view:panel_window())
    local lines = _G.panel()
    vim.api.nvim_win_set_cursor(0, { #lines - 1, 0 })
    view:open_under_cursor()
  ]])
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == "alpha.lua"
    end),
    true
  )
  eq(child.lua_get("{ _G.current(), _G.panel()[#_G.panel()] }"), { "2.1 Old a1", ">   2.1 Old a1" })
  child.lua([[
    local view = require("duet.review.ui").current()
    vim.api.nvim_set_current_win(view:panel_window())
    local lines = _G.panel()
    vim.api.nvim_win_set_cursor(0, { #lines - 5, 0 })
    view:open_under_cursor()
  ]])
  eq(child.lua_get("{ _G.page_lines()[3], _G.panel()[#_G.panel() - 5], _G.highlighted('new') }"), {
    "Rename",
    "> Overview",
    {},
  })
end

T["two step keys at once: the second step's file stays, not the first one read late"] = function()
  child.lua([[
    local w = vim.deepcopy(_G.WALK)
    w.groups = {
      {
        title = "Two",
        steps = {
          { title = "Zeta", body = "", file = "zeta.lua", line = 2 },
          { title = "Alpha", body = "", file = "alpha.lua", side = "old", line = 1 },
        },
      },
    }
    _G.walk(w)
    -- The review shows alpha.lua, its first file; zeta.lua is being read when the second key
    -- asks for alpha.lua again.
    local view = require("duet.review.ui").current()
    view:extra_key("]s").run(view)
    view:extra_key("]s").run(view)
  ]])
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.ui').current().shown") == "alpha.lua"
        and #child.lua_get("_G.highlighted('old')") > 0
    end),
    true
  )
  -- Long enough for zeta.lua's read to end.
  h.settle(300)
  eq(child.lua_get("{ require('duet.review.ui').current().shown, _G.highlighted('old') }"), {
    "alpha.lua",
    range(1, 1),
  })
end

T["a show before the files are listed shows its file once they are"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({ cwd = _G.project }, cb)
    end))
    local view = assert(_G.open_view(src, {}))
    local listed = view.files ~= nil
    view:show("zeta.lua", "+", 3, function(ok)
      _G.shown_ok = ok
    end)
    assert(_G.wait(function()
      return _G.shown_ok ~= nil
    end), "show() never done")
    return { listed, _G.shown_ok, view.shown, vim.api.nvim_win_get_cursor(view:windows().new)[1] }
  ]])
  eq(got, { false, true, "zeta.lua", 3 })
end

T["a show with focus = false moves the cursor in the diff and enters no window or tab"] = function()
  local got = child.lua([[
    local source = require("duet.review.source")
    local src = assert(source.wait(function(cb)
      source.resolve({ cwd = _G.project }, cb)
    end))
    local view = assert(_G.open_view(src, {}))
    assert(_G.wait(function()
      return view.shown ~= nil
    end), "no file shown")
    -- Back in the first tab, as a user who left the review while it loaded.
    vim.cmd("tabfirst")
    local win, alt = vim.api.nvim_get_current_win(), vim.fn.tabpagenr("#")
    local entered = 0
    vim.api.nvim_create_autocmd({ "WinEnter", "TabEnter" }, {
      callback = function()
        entered = entered + 1
      end,
    })
    view:show("zeta.lua", "+", 3, function(ok)
      _G.shown_ok = ok
    end, { focus = false })
    assert(_G.wait(function()
      return _G.shown_ok ~= nil
    end), "show() never done")
    return {
      _G.shown_ok,
      view.shown,
      vim.api.nvim_win_get_cursor(view:windows().new)[1],
      vim.api.nvim_get_current_win() == win,
      vim.fn.tabpagenr("#") == alt,
      entered,
    }
  ]])
  eq(got, { true, "zeta.lua", 3, true, true, 0 })
end

-- In the child: `_G.source()`, the uncommitted changes of the project resolved.
local SOURCE = [[
  _G.source = function()
    local source = require("duet.review.source")
    return assert(source.wait(function(cb)
      source.resolve({ cwd = _G.project }, cb)
    end))
  end
]]

T["<CR> on an entry of an outline before the files are listed shows it once they are"] = function()
  child.lua(SOURCE)
  local got = child.lua([[
    local view = assert(_G.open_view(_G.source(), {
      outline = {
        entries = { { label = "the step", file = "zeta.lua", line = 3 } },
        on_select = function(i)
          _G.selected = i
        end,
      },
    }))
    local listed = view.files ~= nil
    -- The entry's row: the last of the panel.
    vim.api.nvim_win_set_cursor(view:panel_window(), { vim.api.nvim_buf_line_count(view:panel_buffer()), 0 })
    view:open_under_cursor()
    assert(_G.wait(function()
      return view.shown == "zeta.lua"
    end), "zeta.lua not shown")
    return { listed, _G.selected, vim.api.nvim_win_get_cursor(view:windows().new)[1] }
  ]])
  eq(got, { false, 1, 3 })
end

-- Issue #517: a step's entry has no line; the explanation's on_select puts the cursor on it.
T["<CR> on a step's entry before the files are listed ends on the step's line"] = function()
  local got = child.lua([[
    local ui = require("duet.review.ui")
    local open = ui.open
    -- Right after the review opens, before its files are listed: <CR> on step 1.2's entry.
    ui.open = function(...)
      local view, err = open(...)
      ui.open = open
      if view then
        vim.schedule(function()
          _G.listed = view.files ~= nil
          -- In the panel (the overview's page has the focus once the explanation opens).
          vim.api.nvim_set_current_win(view:panel_window())
          local lines = vim.api.nvim_buf_get_lines(view:panel_buffer(), 0, -1, false)
          for i, line in ipairs(lines) do
            if line:find("1.2 Zeta", 1, true) then
              vim.api.nvim_win_set_cursor(view:panel_window(), { i, 0 })
            end
          end
          view:open_under_cursor()
        end)
      end
      return view, err
    end
    local w = {
      title = "Two",
      overview = "Two files.",
      groups = {
        {
          title = "Both",
          steps = {
            { title = "Alpha", body = "", file = "alpha.lua", side = "old", line = 1 },
            { title = "Zeta", body = "", file = "zeta.lua", line = 3 },
          },
        },
      },
    }
    _G.walk(w)
    local view = ui.current()
    assert(_G.wait(function()
      return view.shown == "zeta.lua" and vim.api.nvim_win_get_cursor(view:windows().new)[1] == 3
    end), "zeta.lua:3 not shown")
    return { _G.listed, view.shown, vim.api.nvim_win_get_cursor(view:windows().new)[1], _G.current() }
  ]])
  eq(got, { false, "zeta.lua", 3, "1.2 Zeta" })
end

T["after a failed listing, a show during R waits for the new listing"] = function()
  child.lua(SOURCE)
  local got = child.lua([[
    local src = _G.source()
    local files = src.files
    local fail = true
    src.files = function(self, cb)
      if fail then
        fail = false
        return vim.schedule(function()
          cb(nil, "review: listing broke")
        end)
      end
      return files(self, cb)
    end
    local view = assert(_G.open_view(src, {}))
    assert(_G.wait(function()
      for _, note in ipairs(_G.notes) do
        if note.msg:find("listing broke", 1, true) then
          return true
        end
      end
      return false
    end), "the listing did not fail")
    view:reload()
    view:show("zeta.lua", "+", 2, function(ok)
      _G.shown_ok = ok
    end)
    assert(_G.wait(function()
      return _G.shown_ok ~= nil
    end), "show() never done")
    return { _G.shown_ok, view.shown }
  ]])
  eq(got, { true, "zeta.lua" })
end

T["a failed R while an earlier R lists: a show waits for that listing"] = function()
  child.lua(SOURCE)
  local got = child.lua([[
    local source = require("duet.review.source")
    local real = _G.source()
    -- A failing first listing, so the view has an error.
    local broken = setmetatable({ files = function(_, cb)
      vim.schedule(function()
        cb(nil, "review: listing broke")
      end)
    end }, { __index = real })
    local view = assert(_G.open_view(broken, { spec = { cwd = _G.project } }))
    assert(_G.wait(function()
      for _, note in ipairs(_G.notes) do
        if note.msg:find("listing broke", 1, true) then
          return true
        end
      end
      return false
    end), "the listing did not fail")
    -- The first R lists slowly (until `release`), the second one fails to resolve.
    local release
    local slow = setmetatable({ files = function(self, cb)
      release = function()
        real.files(self, cb)
      end
    end }, { __index = real })
    local resolves = { slow }
    -- selene: allow(incorrect_standard_library_use)
    source.resolve = function(_, cb)
      local next_source = table.remove(resolves, 1)
      vim.schedule(function()
        cb(next_source, next_source == nil and "review: no such ref" or nil)
      end)
    end
    view:reload()
    assert(_G.wait(function()
      return release ~= nil
    end), "the first R did not list")
    view:reload()
    assert(_G.wait(function()
      for _, note in ipairs(_G.notes) do
        if note.msg:find("no such ref", 1, true) then
          return true
        end
      end
      return false
    end), "the second R did not fail")
    view:show("zeta.lua", "+", 2, function(ok)
      _G.shown_ok = ok
    end)
    local early = _G.shown_ok
    release()
    assert(_G.wait(function()
      return _G.shown_ok ~= nil
    end), "show() never done")
    return { early, _G.shown_ok, view.shown }
  ]])
  eq(got, { vim.NIL, true, "zeta.lua" })
end

T["a show before the listing that fails: the first file is shown, as without it"] = function()
  child.lua(SOURCE)
  local got = child.lua([[
    local src = _G.source()
    local old_lines = src.old_lines
    src.old_lines = function(self, file, cb)
      if file.path == "zeta.lua" then
        return vim.schedule(function()
          cb(nil, "unreadable")
        end)
      end
      return old_lines(self, file, cb)
    end
    local view = assert(_G.open_view(src, {}))
    view:show("zeta.lua", "+", 2, function(ok)
      _G.shown_ok = ok
    end)
    assert(_G.wait(function()
      return _G.shown_ok ~= nil and view.shown ~= nil
    end), "nothing shown")
    return { _G.shown_ok, view.shown }
  ]])
  eq(got, { false, "alpha.lua" })
end

T["<LocalLeader>r on the file's own buffer marks the current step reviewed"] = function()
  child.lua([[
    vim.g.maplocalleader = ","
    _G.walk()
    local view = require("duet.review.ui").current()
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return #_G.highlighted("new") > 0
    end), "not on the first step")
  ]])
  eq(child.lua_get("vim.fs.basename(vim.api.nvim_buf_get_name(0))"), "zeta.lua")
  child.type_keys(",r")
  eq(
    h.wait(function()
      return child.lua_get("_G.page_lines()[3]") == "Group 1/2 · Step 2/2 · Zeta"
    end),
    true
  )
  local panel = child.lua_get("_G.panel()")
  eq(panel[#panel - 3], " " .. h.glyph(0xEAB2) .. "   1.1 The change")
end

T["r on a step under the panel's cursor leaves the cursor there"] = function()
  child.lua([[
    _G.walk()
    local view = require("duet.review.ui").current()
    vim.api.nvim_set_current_win(view:panel_window())
    vim.api.nvim_win_set_cursor(0, { #_G.panel(), 0 })
  ]])
  child.type_keys("r")
  local got = child.lua_get("{ _G.panel(), vim.api.nvim_win_get_cursor(0)[1] }")
  eq({ got[1][#got[1]], got[2] }, { " " .. h.glyph(0xEAB2) .. "   2.1 Old a1", #got[1] })
  -- The current entry is still the overview.
  eq(got[1][#got[1] - 5], ">  Overview")
end

T["r on the overview's or a group's row in the panel marks nothing"] = function()
  child.lua([[
    _G.walk()
    local view = require("duet.review.ui").current()
    -- On the first step, then in the panel on the overview's row.
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return #_G.highlighted("new") > 0
    end), "not on the first step")
    vim.api.nvim_set_current_win(view:panel_window())
    for i, line in ipairs(_G.panel()) do
      if line:find("Overview", 1, true) then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
  ]])
  child.type_keys("r")
  local panel = child.lua_get("_G.panel()")
  eq(vim.tbl_contains(panel, " " .. h.glyph(0xEAB2) .. "   1.1 The change"), false)
  eq(child.lua_get("_G.current()"), "1.1 The change")
  local notes = child.lua_get("_G.notes")
  eq(notes[#notes].msg, "[duet] explanation: no step here to mark reviewed")
  eq(notes[#notes].level, vim.log.levels.WARN)
end

T["a deleted file under a symlinked root is the diff's"] = function()
  local got = child.lua([[
    h.write_file(_G.project, "gone.lua", { "g1" })
    h.git(_G.project, "add", "gone.lua")
    h.git(_G.project, "commit", "-q", "-m", "gone")
    os.remove(_G.project .. "/gone.lua")
    local link = vim.fs.dirname(_G.project) .. "/link"
    assert(vim.uv.fs_symlink(_G.project, link))
    local w = vim.deepcopy(_G.WALK)
    w.groups[2].steps[1].file = link .. "/gone.lua"
    local id = _G.walk(w)
    require("duet.review.session").current():discard()
    return _G.poll_of(id)
  ]])
  eq(got, { state = "done", result = "The user closed the review without comments." })
end

T["in a session of a subdirectory, a path is the subdirectory's first"] = function()
  local got = child.lua([[
    vim.fn.mkdir(_G.project .. "/sub", "p")
    h.git_repo({
      { files = { ["package.json"] = { "{}" }, ["sub/package.json"] = { "{}" } }, message = "packages" },
      { files = { ["package.json"] = { "{ }" }, ["sub/package.json"] = { "{ }" } } },
    }, { root = _G.project })
    local sub = assert(require("duet.terminal").Session.new(require("duet.agents").get("fake"), {
      root = _G.project .. "/sub",
      hidden = true,
    }))
    local walk = {
      title = "Packages",
      overview = "",
      groups = { { title = "One", steps = { { title = "This one", body = "", file = "package.json", line = 1 } } } },
    }
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(sub.id, "explain", walk))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end), "no review: " .. vim.inspect(require("duet.broker").poll(id)))
    local view = require("duet.review.ui").current()
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return #_G.highlighted("new") > 0
    end), "not on the step")
    return view.shown
  ]])
  eq(got, "sub/package.json")
end

T["in a session of a subdirectory, a context path is the subdirectory's, else the repository's"] = function()
  local got = child.lua([[
    h.git_repo({
      { files = { ["sub/own.lua"] = { "o1" } }, message = "own" },
      { files = { ["zeta.lua"] = { "z1", "z2", "z3", "z4" } } },
    }, { root = _G.project })
    local sub = assert(require("duet.terminal").Session.new(require("duet.agents").get("fake"), {
      root = _G.project .. "/sub",
      hidden = true,
    }))
    local walk = {
      title = "Context",
      overview = "",
      groups = {
        {
          title = "One",
          steps = {
            -- sub/own.lua: the session's root has it.
            { title = "Own", body = "", file = "own.lua", line = 1 },
            -- No sub/ctx.lua: the repository's root's ctx.lua.
            { title = "Repo", body = "", file = "ctx.lua", line = 3 },
          },
        },
      },
    }
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(sub.id, "explain", walk))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end), "no review: " .. vim.inspect(require("duet.broker").poll(id)))
    local view = require("duet.review.ui").current()
    return vim.tbl_map(function(file)
      return { file.path, file.context or false }
    end, view.files)
  ]])
  eq(got, { { "zeta.lua", false }, { "sub/own.lua", true }, { "ctx.lua", true } })
end

---Submit `walk` from a hidden session of the fake agent in `rel` under the project (nil: the
---project), wait for its review, and give its files as `{ path, context }`.
---@param walk table
---@param rel? string
---@return table[]
local function files_of_walk(walk, rel)
  return child.lua(
    [[
    local walk, rel = ...
    local session = assert(require("duet.terminal").Session.new(require("duet.agents").get("fake"), {
      root = rel and (_G.project .. "/" .. rel) or _G.project,
      hidden = true,
    }))
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(session.id, "explain", walk))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
    end), "no review: " .. vim.inspect(require("duet.broker").poll(id)))
    return vim.tbl_map(function(file)
      return { file.path, file.context or false }
    end, require("duet.review.ui").current().files)
  ]],
    { walk, rel }
  )
end

T["in a session of a subdirectory, a path of the repository's root that is in the diff is a diff step"] = function()
  child.lua([[
    h.git_repo({
      { files = { ["sub/own.lua"] = { "o1" }, ["lib/a.lua"] = { "l1" } }, message = "lib" },
      { files = { ["lib/a.lua"] = { "L1" } } },
    }, { root = _G.project })
  ]])
  -- Not under sub/: the repository's root's lib/a.lua, a file of the diff, listed once.
  local walk = {
    title = "Lib",
    overview = "",
    groups = { { title = "One", steps = { { title = "A", body = "", file = "./lib/./a.lua", line = 1 } } } },
  }
  eq(files_of_walk(walk, "sub"), { { "lib/a.lua", false } })
end

T["on a file system that ignores case, a path of the diff in another case is a diff step"] = function()
  if child.lua_get("vim.uv.fs_stat(_G.project .. '/ZETA.lua') == nil") then
    MiniTest.skip("the file system tells case apart")
  end
  local walk = {
    title = "Case",
    overview = "",
    groups = { { title = "One", steps = { { title = "Z", body = "", file = "ZETA.lua", line = 2 } } } },
  }
  eq(files_of_walk(walk), { { "alpha.lua", false }, { "zeta.lua", false } })
end

-- Expanded, the name would be zeta.lua (in the diff) or ctx.lua (not in it), which have no line 4.
T["a file named $NAME while NAME is set (#852)"] = MiniTest.new_set({
  parametrize = {
    { "a file of the diff, relative", true, "$DUET_T852.lua" },
    { "a file of the diff, absolute", true, "%s/$DUET_T852.lua" },
    { "a context file, relative", false, "$DUET_T852.lua" },
    { "a context file, absolute", false, "%s/$DUET_T852.lua" },
    { "a context file, from a subdirectory's session", false, "$DUET_T852.lua", "sub" },
  },
})

T["a file named $NAME while NAME is set (#852)"]["%s"] = function(_, changed, path, rel)
  child.lua(
    [[
    local changed = ...
    local name = "$DUET_T852.lua"
    h.write_file(_G.project, name, { "l1", "l2", "l3", "l4" })
    h.git(_G.project, "add", name)
    h.git(_G.project, "commit", "-q", "-m", "literal")
    if changed then
      h.write_file(_G.project, name, { "l1", "l2", "l3", "L4" })
    end
    vim.fn.mkdir(_G.project .. "/sub", "p")
    vim.env.DUET_T852 = changed and "zeta" or "ctx"
  ]],
    { changed }
  )
  if path:sub(1, 2) == "%s" then
    path = child.lua_get("_G.project") .. path:sub(3)
  end
  local walk = {
    title = "Literal",
    overview = "",
    groups = { { title = "One", steps = { { title = "L", body = "", file = path, line = 4 } } } },
  }
  local alpha, zeta = { "alpha.lua", false }, { "zeta.lua", false }
  local want = changed and { { "$DUET_T852.lua", false }, alpha, zeta } or { alpha, zeta, { "$DUET_T852.lua", true } }
  eq(files_of_walk(walk, rel), want)
end

T["a renamed file's old path names the file, on its old side"] = function()
  local got = child.lua([[
    h.commit(_G.project, "changes")
    h.git(_G.project, "mv", "alpha.lua", "beta.lua")
    h.commit(_G.project, "rename")
    local walk = {
      title = "Rename",
      overview = "",
      base = "HEAD~1",
      against = "HEAD",
      groups = {
        { title = "One", steps = { { title = "Was alpha", body = "", file = "alpha.lua", side = "old", line = 2 } } },
      },
    }
    _G.walk(walk)
    local view = require("duet.review.ui").current()
    view:extra_key("]s").run(view)
    assert(_G.wait(function()
      return #_G.highlighted("old") > 0
    end), "not on the step")
    return { view.shown, _G.highlighted("old") }
  ]])
  eq(got, { "beta.lua", range(2, 2) })
end

T["the help lists the step keys and r in place of the file's"] = function()
  child.lua("_G.walk()")
  local help = child.lua_get("require('duet.review.ui').current():help()")
  local function has(prefix)
    for _, line in ipairs(help) do
      if vim.startswith(line, prefix) then
        return true
      end
    end
    return false
  end
  eq({
    has("  ]s             next step of the explanation"),
    has("  [s             previous step of the explanation"),
    has("  r              mark the step reviewed"),
    has("  r              mark the file reviewed"),
    has("  and ]s [s"),
  }, { true, true, true, false, true })
end

return T
