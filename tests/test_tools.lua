-- Integration tests of the built-in tools open_file and get_context (issue #14), and of
-- request_review's errors (issue #21; its reviews are in tests/e2e/test_request_review.lua) and of
-- review_document (#22; also in tests/e2e/test_review_document.lua), through the broker (submit, then poll) in a child Neovim, with no agent on the other end: a fake agent
-- (`cat`) runs in the terminal so the calls come from a real session. Also the pieces they
-- rest on: the tab's last code window (duet.util) and the last selection (duet.context).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a project with files, a session of the fake agent, and `_G.call(tool, args)`,
-- which submits from that session and waits for the result.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project .. "/lua", "p")
  local lines = {}
  for i = 1, 10 do
    lines[i] = "line " .. i
  end
  vim.fn.writefile(lines, project .. "/a.lua")
  vim.fn.writefile({ "local b = 1", "return b" }, project .. "/lua/b.lua")
  vim.cmd.cd(project)
  _G.project = vim.fs.normalize(vim.uv.fs_realpath(project))
  -- It draws a line at start: an adapter without read_screen is ready once its output goes quiet.
  h.fake_agent({ script = "echo READY; exec cat" })
  require("duet").setup({ agent = "fake" })
  _G.call = function(tool, args, session_id)
    local broker = require("duet.broker")
    local id = assert(broker.submit(session_id or (_G.s and _G.s.id) or "none", tool, args or vim.NIL))
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
  -- The window and buffer of a file, by its name relative to the project.
  _G.win_of = function(rel)
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
      if name == vim.fs.joinpath(_G.project, rel) then
        return win
      end
    end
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

---Wait until the child is in `mode`. Terminal mode starts once a call into the child has
---returned, so the wait is done from here.
---@param mode string
---@return boolean
local function wait_mode(mode)
  return h.wait(function()
    return child.api.nvim_get_mode().mode == mode
  end)
end

---Edit `rel` in the first window (`false`: keep the current file), then open the agent's
---terminal (focused, Terminal mode).
---@param rel? string|false
local function edit_then_open(rel)
  child.lua(
    [[
    if ... then
      vim.cmd.edit(...)
    end
    _G.code = vim.api.nvim_get_current_win()
    _G.s = assert(require("duet.terminal").open())
  ]],
    { rel == nil and "lua/b.lua" or rel }
  )
  eq(wait_mode("t"), true)
end

-- open_file -----------------------------------------------------------------

T["open_file"] = MiniTest.new_set()

T["open_file"]["opens an existing file with the cursor on the line; focus stays in the terminal"] = function()
  edit_then_open()
  local got = child.lua([[
    local poll = _G.call("open_file", { path = "a.lua", line = 4 })
    local win = _G.win_of("a.lua")
    return {
      poll = poll,
      cursor = win and vim.api.nvim_win_get_cursor(win),
      in_terminal = vim.api.nvim_get_current_win() == _G.s:window(),
    }
  ]])
  eq(got.poll, { state = "done", result = "opened a.lua:4" })
  eq(got.cursor, { 4, 0 })
  eq(got.in_terminal, true)
  eq(wait_mode("t"), true)
end

T["open_file"]["a missing file is an error result"] = function()
  edit_then_open()
  local poll = child.lua_get([[_G.call("open_file", { path = "nope.lua", line = 1 })]])
  eq(poll.state, "error")
  eq(poll.result, "open_file: no such file: " .. child.lua_get("_G.project") .. "/nope.lua")
end

T["open_file"]["results"] = MiniTest.new_set({
  parametrize = {
    { "no line", { path = "a.lua" }, "opened a.lua" },
    { "a range", { path = "a.lua", line = 2, end_line = 5 }, "opened a.lua:2-5" },
    { "a range past the end is clamped", { path = "a.lua", line = 9, end_line = 50 }, "opened a.lua:9-10" },
    { "a line past the end is clamped", { path = "a.lua", line = 50 }, "opened a.lua:10" },
    { "relative to the session's root", { path = "lua/b.lua", line = 2 }, "opened lua/b.lua:2" },
    { "./ and .. are resolved", { path = "./lua/../a.lua", line = 1 }, "opened a.lua:1" },
  },
})

T["open_file"]["results"]["%s"] = function(_, args, want)
  edit_then_open("a.lua")
  eq(child.lua_get("_G.call('open_file', ...)", { args }), { state = "done", result = want })
end

T["open_file"]["an absolute path, in the project or outside it"] = function()
  edit_then_open()
  local got = child.lua([[
    local outside = vim.fn.tempname() .. ".txt"
    vim.fn.writefile({ "x", "y" }, outside)
    outside = vim.fs.normalize(vim.uv.fs_realpath(outside))
    return {
      inside = _G.call("open_file", { path = _G.project .. "/a.lua", line = 3 }),
      outside = _G.call("open_file", { path = outside, line = 2 }),
      path = outside,
    }
  ]])
  eq(got.inside, { state = "done", result = "opened a.lua:3" })
  eq(got.outside, { state = "done", result = "opened " .. got.path .. ":2 (outside the project)" })
end

T["open_file"]["a file named $NAME while NAME is set, relative or absolute (#189)"] = function()
  edit_then_open()
  local got = child.lua([[
    -- Expanded, the name would be a.lua, which exists.
    vim.fn.writefile({ "literal" }, _G.project .. "/$DUET_T189.lua")
    vim.env.DUET_T189 = "a"
    local function opened(path)
      local poll = _G.call("open_file", { path = path, line = 1 })
      local win = _G.win_of("$DUET_T189.lua")
      return { poll = poll, lines = win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false) }
    end
    return { relative = opened("$DUET_T189.lua"), absolute = opened(_G.project .. "/$DUET_T189.lua") }
  ]])
  local want = { poll = { state = "done", result = "opened $DUET_T189.lua:1" }, lines = { "literal" } }
  eq(got, { relative = want, absolute = want })
end

T["open_file"]["errors"] = MiniTest.new_set({
  parametrize = {
    { "no path", {}, "open_file: path must be a non-empty string" },
    { "an empty path", { path = "" }, "open_file: path must be a non-empty string" },
    { "line 0", { path = "a.lua", line = 0 }, "open_file: line must be an integer of at least 1" },
    { "a string line", { path = "a.lua", line = "3" }, "open_file: line must be an integer of at least 1" },
    { "a fractional line", { path = "a.lua", line = 1.5 }, "open_file: line must be an integer of at least 1" },
    { "end_line without line", { path = "a.lua", end_line = 3 }, "open_file: end_line needs line" },
    { "end_line before line", { path = "a.lua", line = 5, end_line = 3 }, "open_file: end_line 3 is before line 5" },
    { "a non-boolean focus", { path = "a.lua", focus = "yes" }, "open_file: focus must be a boolean" },
    { "a directory", { path = "lua" }, "open_file: %s/lua is a directory, not a file" },
  },
})

T["open_file"]["errors"]["%s"] = function(_, args, want)
  edit_then_open()
  local poll = child.lua_get("_G.call('open_file', ...)", { args })
  eq(poll, { state = "error", result = want:format(child.lua_get("_G.project")) })
end

-- An absolute path, so not in the table above: its expected string has no project root.
T["open_file"]["refuses a path that is not a regular file"] = MiniTest.new_set({
  parametrize = { { "a FIFO" }, { "a character device" } },
})

T["open_file"]["refuses a path that is not a regular file"]["%s"] = function(kind)
  edit_then_open()
  local path = "/dev/null"
  if kind == "a FIFO" then
    -- No writer ever opens it: an `:edit` of it would block the editor for good.
    path = vim.fs.normalize(vim.fn.tempname() .. ".fifo")
    eq(vim.fn.system({ "mkfifo", path }), "")
    MiniTest.finally(function()
      vim.fn.delete(path)
    end)
  end
  local got = child.lua_get(
    [[(function(path)
      local bufs = #vim.api.nvim_list_bufs()
      local t0 = vim.uv.hrtime()
      local poll = _G.call("open_file", { path = path })
      return {
        poll = poll,
        bufs = #vim.api.nvim_list_bufs() - bufs,
        quick = (vim.uv.hrtime() - t0) / 1e6 < 2000,
        loaded = vim.fn.bufnr(path) ~= -1,
      }
    end)(...)]],
    { path }
  )
  eq(got, {
    poll = { state = "error", result = ("open_file: %s is not a regular file"):format(path) },
    bufs = 0,
    quick = true,
    loaded = false,
  })
end

T["request_review"] = MiniTest.new_set()

T["request_review"]["errors"] = MiniTest.new_set({
  parametrize = {
    { "a number base", { base = 1 }, "request_review: base must be a string" },
    { "against without base", { against = "HEAD" }, "request_review: against needs base" },
    { "a string staged", { staged = "yes" }, "request_review: staged must be a boolean" },
    { "a string untracked", { untracked = "no" }, "request_review: untracked must be a boolean" },
    { "files not a list", { files = { a = "x" } }, "request_review: files must be an array of paths" },
    { "an empty path in files", { files = { "" } }, "request_review: files must be an array of paths" },
    { "a table description", { description = { "x" } }, "request_review: description must be a string" },
  },
})

T["request_review"]["errors"]["%s"] = function(_, args, want)
  edit_then_open()
  eq(child.lua_get("_G.call('request_review', ...)", { args }), { state = "error", result = want })
  -- Nothing opened, and the next call is not refused as a second one.
  eq(#child.api.nvim_list_tabpages(), 1)
  local poll = child.lua_get("_G.call('request_review', ...)", { args })
  eq(poll.result, want)
end

-- In the child: the project as a git repository whose a.lua has an uncommitted change, and
-- `_G.request(args?)`, which submits request_review from the session and waits for its review
-- (returning the request id).
local REVIEW_PRELUDE = [[
  h.git_repo(nil, { root = _G.project })
  h.git(_G.project, "add", "a.lua")
  h.git(_G.project, "commit", "-q", "-m", "initial")
  vim.fn.writefile({ "line one" }, _G.project .. "/a.lua")
  _G.request = function(args)
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(_G.s.id, "request_review", args or vim.NIL))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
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
]]

T["request_review"]["q right after a cancel, before its on_cancel ran: the annotations go as a prompt"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  child.lua([[
    local broker = require("duet.broker")
    _G.id = _G.request()
    local review = require("duet.review.session").current()
    assert(review.view.store:add({ file = "a.lua", side = "+", start_line = 1, text = "why one?" }))
    -- The agent cancels and the user submits in the same turn.
    broker.cancel(_G.id)
    review:submit()
  ]])
  eq(child.lua_get([[_G.h.wait_for_text(_G.s.buf, "## a.lua:1 (+)")]]), true)
end

T["request_review"]["a review that cannot keep annotations: q says so, not approval"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  child.lua([[require("duet.review.store").Store.new = function() return nil, "store: broken" end]])
  local poll = child.lua([[
    local id = _G.request()
    require("duet.review.session").current():submit()
    return _G.poll_of(id)
  ]])
  eq(poll, {
    state = "done",
    result = "The review could not take annotations: store: broken. Ask the user for their review.",
  })
end

T["request_review"]["from Replace mode, the review opens in Normal mode"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  child.type_keys([[<C-\><C-n>]])
  child.lua("vim.api.nvim_set_current_win(_G.code)")
  child.type_keys("R")
  eq(child.api.nvim_get_mode().mode, "R")
  child.lua("_G.request()")
  eq(child.api.nvim_get_mode().mode, "n")
end

T["request_review"]["a description with CRLF line ends shows its lines without ^M"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  local got = child.lua([[
    _G.request({ description = "Renamed.\r\nWhy: clarity.\r\n" })
    local view = require("duet.review.ui").current()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(view:panel_window()), 0, 4, false)
    return { lines[2], lines[3], lines[4], _G.notes[#_G.notes].msg:find("\r", 1, true) == nil }
  ]])
  eq(got, { "Renamed.", "Why: clarity.", "? help", true })
end

T["request_review"]["the notification is one line, whatever the description"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  child.lua([[_G.request({ description = ("A long first line of the description. "):rep(10) .. "\nAnd a second." })]])
  eq(child.lua_get("_G.notes[#_G.notes]"), {
    msg = "[duet] review: the agent asked for a review: q submits, Q discards",
    level = vim.log.levels.INFO,
  })
end

T["request_review"]["an earlier review that cannot close sends nothing any more"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  local got = child.lua([[
    local id = _G.request()
    local earlier = require("duet.review.session").current()
    assert(earlier.view.store:add({ file = "a.lua", side = "+", start_line = 1, text = "why one?" }))
    earlier:flush()
    assert(_G.poll_of(id).state == "done")
    earlier.view.close = function() return nil, "E37" end
    local second_id = _G.request()
    local note = _G.notes[#_G.notes].msg
    assert(earlier.view.store:add({ file = "a.lua", side = "+", start_line = 1, text = "again?" }))
    earlier:flush()
    local superseded_note = _G.notes[#_G.notes].msg
    local tabs = #vim.api.nvim_list_tabpages()
    -- The second stops waiting; the superseded review, still open, does not keep a third
    -- request of the same changes out.
    require("duet.broker").cancel(second_id)
    assert(_G.wait(function()
      return #require("duet.review.waiting").state().pending == 0
    end))
    local third_id = _G.request()
    return {
      note,
      superseded_note,
      tabs,
      require("duet.broker").poll(third_id).state,
      #vim.api.nvim_list_tabpages(),
    }
  ]])
  eq(got, {
    "[duet] review: the agent asked for a review (the earlier one is superseded: its q sends nothing): q submits, Q discards",
    "[duet] review: superseded by a newer review of the agent",
    3,
    "pending",
    -- The first (superseded) and the third: the second closed.
    3,
  })
  -- Nothing reached the agent.
  eq(child.lua_get([[_G.h.wait_for_text(_G.s.buf, "## a.lua", 300)]]), false)
end

T["request_review"]["a review the agent stopped waiting for is forgotten once it closes"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  local got = child.lua([[
    local id = _G.request()
    local review = require("duet.review.session").current()
    assert(review.view.store:add({ file = "a.lua", side = "+", start_line = 1, text = "why one?" }))
    review:flush()
    assert(_G.poll_of(id).state == "done")
    local before = require("duet.review.waiting").state()
    review:discard()
    return { before, require("duet.review.waiting").state() }
  ]])
  local sid = child.lua_get("_G.s.id")
  eq(got, { { pending = {}, prompting = { sid } }, { pending = {}, prompting = {} } })
end

T["request_review"]["past tool_timeout_ms the review stops waiting, as after a cancel"] = function()
  edit_then_open()
  child.lua(REVIEW_PRELUDE)
  child.lua([[require("duet.config").setup({ agent = "fake", tool_timeout_ms = 300 })]])
  local got = child.lua([[
    local id = _G.request()
    local poll = _G.poll_of(id)
    assert(_G.wait(function()
      return _G.notes[#_G.notes].level == vim.log.levels.WARN
    end))
    return {
      poll,
      _G.notes[#_G.notes].msg,
      require("duet.review.session").current() ~= nil,
      require("duet.review.waiting").state().pending,
    }
  ]])
  eq(got, {
    { state = "cancelled", result = "timeout" },
    "[duet] review: the agent stopped waiting: q sends the annotations as a prompt",
    true,
    {},
  })
end

T["request_review"]["a call from a session duet does not know is an error"] = function()
  edit_then_open()
  eq(child.lua_get("_G.call('request_review', nil, 'nope')"), {
    state = "error",
    result = "request_review: the agent's session is unknown to duet",
  })
end

T["request_review"]["outside a git repository: an error, no review opens"] = function()
  edit_then_open()
  local poll = child.lua_get("_G.call('request_review')")
  eq(poll.state, "error")
  eq(vim.startswith(poll.result, "request_review: "), true)
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- review_document -----------------------------------------------------------------------------

T["review_document"] = MiniTest.new_set()

T["review_document"]["errors"] = MiniTest.new_set({
  parametrize = {
    { "neither content nor path", { title = "t" }, "review_document: give exactly one of content and path" },
    {
      "both content and path",
      { title = "t", content = "x", path = "a.lua" },
      "review_document: give exactly one of content and path",
    },
    { "content without a title", { content = "x" }, "review_document: title is required with content" },
    { "content with a blank title", { title = " ", content = "x" }, "review_document: title is required with content" },
    { "a title of two lines", { title = "a\nb", content = "x" }, "review_document: title must be one line" },
    { "a number title", { title = 1, content = "x" }, "review_document: title must be a string" },
    { "a table content", { title = "t", content = { "x" } }, "review_document: content must be a string" },
    { "an empty path", { path = "" }, "review_document: path must be a non-empty string" },
    { "a directory", { path = "lua" }, "review_document: %s/lua is a directory, not a file" },
    { "a missing file", { path = "nope.md" }, "review_document: no such file: %s/nope.md" },
  },
})

T["review_document"]["errors"]["%s"] = function(_, args, want)
  edit_then_open()
  want = want:format(child.lua_get("_G.project"))
  eq(child.lua_get("_G.call('review_document', ...)", { args }), { state = "error", result = want })
  -- Nothing opened, and the next call is not refused as a second one.
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(child.lua_get("_G.call('review_document', ...)", { args }).result, want)
end

-- In the child: `_G.review(args)`, which submits review_document from the session and waits for
-- its review to show the document (returning the request id), and `_G.poll_of(id)`.
local DOCUMENT_PRELUDE = [[
  _G.review = function(args)
    local before = require("duet.review.session").current()
    local id = assert(require("duet.broker").submit(_G.s.id, "review_document", args))
    assert(_G.wait(function()
      local review = require("duet.review.session").current()
      return review ~= nil and review ~= before and review.view.shown ~= nil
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
]]

T["review_document"]["q answers with the annotations; an empty q approves; Q closes"] = function()
  edit_then_open()
  child.lua(DOCUMENT_PRELUDE)
  local got = child.lua([[
    local out = {}
    local id = _G.review({ title = "plan.md", content = "# Plan\r\nstep one\r\nstep two\r\n" })
    local review = require("duet.review.session").current()
    local buf = vim.api.nvim_get_current_buf()
    out.buffer = { vim.api.nvim_buf_get_name(buf), vim.api.nvim_buf_get_lines(buf, 0, -1, false) }
    out.state = require("duet.review.waiting").state()
    assert(review.view.store:add({ file = "plan.md", side = " ", start_line = 2, text = "which step?" }))
    review:submit()
    out.annotated = _G.poll_of(id)
    id = _G.review({ title = "plan.md", content = "# Plan\nstep one\n" })
    require("duet.review.session").current():submit()
    out.approved = _G.poll_of(id)
    id = _G.review({ title = "plan.md", content = "# Plan\nstep one\n" })
    require("duet.review.session").current():discard()
    out.closed = _G.poll_of(id)
    return out
  ]])
  eq(got.buffer, { "duet://doc/plan.md", { "# Plan", "step one", "step two" } })
  eq(got.state, { pending = { child.lua_get("_G.s.id") }, prompting = {} })
  eq(got.annotated, { state = "done", result = "## plan.md:2 ( )\nwhich step?\n" })
  eq(got.approved, { state = "done", result = "No annotations. The user approved the document." })
  eq(got.closed, { state = "done", result = "The user closed the review without comments." })
end

T["review_document"]["a path relative to the project: its file, titled with the path"] = function()
  edit_then_open()
  child.lua(DOCUMENT_PRELUDE)
  local got = child.lua([[
    local id = _G.review({ path = "lua/b.lua" })
    local buf = vim.api.nvim_get_current_buf()
    local out = { vim.api.nvim_buf_get_name(buf), vim.bo[buf].filetype, vim.api.nvim_buf_get_lines(buf, 0, -1, false) }
    local review = require("duet.review.session").current()
    assert(review.view.store:add({ file = "lua/b.lua", file_level = true, text = "fine" }))
    review:submit()
    out[4] = _G.poll_of(id).result
    return out
  ]])
  eq(got, { "duet://doc/lua/b.lua", "lua", { "local b = 1", "return b" }, "## lua/b.lua (file-level)\nfine\n" })
end

T["review_document"]["a second call while the agent waits is an error"] = function()
  edit_then_open()
  child.lua(DOCUMENT_PRELUDE)
  local got = child.lua([[
    local id = _G.review({ title = "plan.md", content = "x" })
    local second = _G.call("review_document", { title = "other.md", content = "y" })
    local third = _G.call("request_review")
    require("duet.review.session").current():submit()
    return { second, third, _G.poll_of(id), #vim.api.nvim_list_tabpages() }
  ]])
  eq(got, {
    {
      state = "error",
      result = "review_document: a review is already open for this session; wait for the user to finish it",
    },
    {
      state = "error",
      result = "request_review: a review is already open for this session; wait for the user to finish it",
    },
    { state = "done", result = "No annotations. The user approved the document." },
    1,
  })
end

T["review_document"]["a cancelled call leaves the review open; q then sends the annotations as a prompt"] = function()
  edit_then_open()
  child.lua(DOCUMENT_PRELUDE)
  child.lua([[
    _G.id = _G.review({ title = "plan.md", content = "# Plan\nstep one\n" })
    require("duet.broker").cancel(_G.id)
  ]])
  eq(
    h.wait(function()
      return child.lua_get("require('duet.review.waiting').state().prompting[1] == _G.s.id")
    end),
    true
  )
  child.lua([[
    local review = require("duet.review.session").current()
    assert(review.view.store:add({ file = "plan.md", side = " ", start_line = 2, text = "which step?" }))
    review:submit()
  ]])
  eq(child.lua_get([[_G.h.wait_for_text(_G.s.buf, "## plan.md:2 ( )")]]), true)
end

T["review_document"]["a call from a session duet does not know is an error"] = function()
  edit_then_open()
  eq(child.lua_get("_G.call('review_document', { title = 't', content = 'x' }, 'nope')"), {
    state = "error",
    result = "review_document: the agent's session is unknown to duet",
  })
end

T["open_file"]["focus = true moves the focus to the file"] = function()
  edit_then_open()
  local got = child.lua([[
    local poll = _G.call("open_file", { path = "a.lua", line = 2, focus = true })
    return { poll = poll, current = vim.api.nvim_get_current_win() == _G.win_of("a.lua") }
  ]])
  eq(got, { poll = { state = "done", result = "opened a.lua:2" }, current = true })
end

T["open_file"]["a floating terminal is hidden and the focus goes to the file"] = function()
  child.lua([[require("duet").setup({ agent = "fake", terminal = { layout = "float" } })]])
  edit_then_open()
  local got = child.lua([[
    local poll = _G.call("open_file", { path = "a.lua", line = 2 })
    return {
      poll = poll,
      current = vim.api.nvim_get_current_win() == _G.win_of("a.lua"),
      visible = _G.s:is_visible(),
    }
  ]])
  eq(got, { poll = { state = "done", result = "opened a.lua:2" }, current = true, visible = false })
  -- The agent is told so.
  local description = child.lua([[
    for _, tool in ipairs(require("duet.broker").list_tools()) do
      if tool.name == "open_file" then
        return tool.description
      end
    end
  ]])
  eq(description:find("when this terminal floats over the editor, it is hidden", 1, true) ~= nil, true)
  -- And of the other duet floats (a side conversation's): the focus goes to the file from one.
  local others = "Any other duet terminal floating over the editor is hidden too; "
    .. "when the user was in one, the focus goes to the file."
  eq(description:find(others, 1, true) ~= nil, true)
end

T["open_file"]["a call made in the terminal's Normal mode leaves it in Normal mode"] = function()
  edit_then_open()
  child.type_keys([[<C-\><C-n>]])
  eq(wait_mode("nt"), true)
  child.lua([[_G.call("open_file", { path = "a.lua", line = 2 })]])
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.s:window()"), true)
  -- auto_insert's Terminal mode, if asked for, lands once the call has returned.
  eq(
    h.wait(function()
      return child.api.nvim_get_mode().mode == "t"
    end, 300),
    false
  )
  eq(child.api.nvim_get_mode().mode, "nt")
end

---The open_file highlights in the buffer of `a.lua`: `{ first row, end row, group }` each
---(rows 0-based, the end one exclusive).
---@return table[]
local function highlights()
  return child.lua([[
    local buf = vim.fn.bufnr(_G.project .. "/a.lua")
    local ns = vim.api.nvim_create_namespace("duet.open_file")
    return vim.tbl_map(function(mark)
      return { mark[2], mark[4].end_row, mark[4].hl_group }
    end, vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true }))
  ]])
end

---Wait until no open_file highlight is left.
---@return boolean
local function wait_cleared()
  return h.wait(function()
    return #highlights() == 0
  end)
end

T["open_file"]["highlights the range, one at a time, until the timeout"] = function()
  edit_then_open()
  child.lua([[require("duet.tools.open_file").highlight_ms = 300]])
  child.lua([[_G.call("open_file", { path = "a.lua", line = 2, end_line = 4 })]])
  eq(highlights(), { { 1, 4, "DuetOpenRange" } })
  -- A new call replaces it; the last line is highlighted too.
  child.lua([[_G.call("open_file", { path = "a.lua", line = 10 })]])
  eq(highlights(), { { 9, 10, "DuetOpenRange" } })
  eq(wait_cleared(), true)
  -- No line: nothing to highlight.
  child.lua([[_G.call("open_file", { path = "a.lua" })]])
  eq(highlights(), {})
end

T["open_file"]["the highlight goes when the cursor moves in the window, not when it is entered"] = function()
  edit_then_open()
  child.lua([[_G.call("open_file", { path = "a.lua", line = 3, end_line = 5 })]])
  eq(wait_mode("t"), true)
  child.lua([[vim.api.nvim_set_current_win(_G.win_of("a.lua"))]])
  eq(wait_mode("n"), true)
  -- CursorMoved of the enter has fired by now.
  child.type_keys("<Esc>")
  eq(highlights(), { { 2, 5, "DuetOpenRange" } })
  child.type_keys("j")
  eq(wait_cleared(), true)
end

-- get_context ---------------------------------------------------------------

T["get_context"] = MiniTest.new_set()

T["get_context"]["the selection made before focusing the terminal, the cursor line and diagnostics"] = function()
  child.lua([[
    vim.cmd.edit("a.lua")
    local ns = vim.api.nvim_create_namespace("test")
    vim.diagnostic.set(ns, 0, { { lnum = 4, col = 0, severity = vim.diagnostic.severity.ERROR, message = "bad" } })
  ]])
  -- Select lines 2 and 3, leave visual mode, move on, then open the terminal.
  child.type_keys("2G", "V", "j", "<Esc>", "6G")
  edit_then_open(false)
  local poll = child.lua_get([[_G.call("get_context")]])
  eq(poll, {
    state = "done",
    result = table.concat({
      "this:\na.lua:L6\n```lua\nline 6\n```",
      "selection:\na.lua:L2-L3\n```lua\nline 2\nline 3\n```",
      "diagnostics:\na.lua:5: [ERROR] bad",
    }, "\n\n"),
  })
end

T["get_context"]["this: the cursor line's reference and the line as a code block"] = function()
  child.lua([[
    vim.cmd.edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 8, 9, false, { "local x = `a` .. ```b```" })
  ]])
  child.type_keys("9G")
  edit_then_open(false)
  eq(child.lua_get([[_G.call("get_context", { include = { "this" } })]]), {
    state = "done",
    result = "this:\na.lua:L9\n````lua\nlocal x = `a` .. ```b```\n````",
  })
end

T["get_context"]["this: a live visual range gives its whole lines"] = function()
  child.lua([[
    vim.cmd.edit("a.lua")
    _G.s = assert(require("duet.terminal").open())
    vim.cmd.wincmd("p")
  ]])
  -- A character-wise selection from inside line 3 to inside line 7, still active.
  child.type_keys("3G", "3|", "v", "7G", "2|")
  eq(child.api.nvim_get_mode().mode, "v")
  eq(child.lua_get([[_G.call("get_context", { include = { "this" } })]]), {
    state = "done",
    result = "this:\na.lua:L3-L7\n```lua\nline 3\nline 4\nline 5\nline 6\nline 7\n```",
  })
end

T["get_context"]["this: a blank line gives the reference alone"] = function()
  child.lua([[
    vim.cmd.edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 3, 4, false, { "  " })
  ]])
  child.type_keys("4G")
  edit_then_open(false)
  eq(child.lua_get([[_G.call("get_context", { include = { "this" } })]]), { state = "done", result = "this: a.lua:L4" })
end

T["get_context"]["include picks the sections; an unknown name is an error"] = function()
  edit_then_open("lua/b.lua")
  eq(
    child.lua_get([[_G.call("get_context", { include = { "file", "selection" } })]]),
    { state = "done", result = "file: lua/b.lua\n\nselection: (none)" }
  )
  local poll = child.lua_get([[_G.call("get_context", { include = { "this", "nope" } })]])
  eq(poll.state, "error")
  eq(poll.result:find("get_context: unknown include 'nope' (known: buffers, ", 1, true) ~= nil, true)
  eq(
    child.lua_get([[_G.call("get_context", { include = "this" })]]),
    { state = "error", result = "get_context: include must be a non-empty list of names" }
  )
end

T["get_context"]["no code window: says so"] = function()
  child.lua([[
    vim.cmd("tabnew")
    vim.bo.buftype = "nofile"
  ]])
  eq(child.lua_get([[_G.call("get_context")]]), { state = "done", result = "No file is open in the editor." })
end

T["get_context"]["no code window: the file's sections say so, the others run"] = function()
  child.lua([[
    vim.cmd.edit("a.lua")
    vim.cmd("tabnew")
    vim.bo.buftype = "nofile"
  ]])
  eq(child.lua_get([[_G.call("get_context", { include = { "this", "buffers", "diagnostics" } })]]), {
    state = "done",
    result = "this: (no file is open in the editor)\n\nbuffers:\na.lua\n\ndiagnostics: (no file is open in the editor)",
  })
end

T["get_context"]["no code window: a provider of the user's says so too"] = function()
  child.lua([[
    require("duet.context").register("mine", function(ctx)
      return { text = vim.api.nvim_buf_get_name(ctx.buf), data = {} }
    end)
    vim.cmd("tabnew")
    vim.bo.buftype = "nofile"
  ]])
  eq(
    child.lua_get([[_G.call("get_context", { include = { "mine", "buffers" } })]]).result:sub(1, 39),
    "mine: (no file is open in the editor)\n\n"
  )
end

-- The pieces ----------------------------------------------------------------

T["code_window() prefers the tab's last code window to the previous one"] = function()
  -- Windows: c.lua (first in the tab), a.lua, then help; the user goes a.lua → help → terminal.
  local got = child.lua([[
    vim.cmd.edit("lua/b.lua")
    local first = vim.api.nvim_get_current_win()
    vim.cmd("vsplit a.lua")
    local a = vim.api.nvim_get_current_win()
    -- The session starts here, so tracking starts with a.lua current.
    _G.s = assert(require("duet.terminal").ensure())
    vim.cmd("help")
    local help = vim.api.nvim_get_current_win()
    assert(_G.s:show())
    vim.api.nvim_set_current_win(_G.s:window())
    local util = require("duet.util")
    return {
      prev_is_help = vim.fn.win_getid(vim.fn.winnr("#")) == help,
      found = util.code_window() == a,
      not_first = a ~= first,
      editor = require("duet.context").editor().win == a,
    }
  ]])
  eq(got, { prev_is_help = true, found = true, not_first = true, editor = true })
end

T["the last code window moved to another tab is not the tab's any more"] = function()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    local a = vim.api.nvim_get_current_win()
    _G.s = assert(require("duet.terminal").ensure())
    vim.cmd("help")
    vim.api.nvim_set_current_win(a)
    -- a.lua's window (its id kept) goes to a second tab, leaving only help in the first.
    -- (CTRL-W T would make a new window.)
    vim.cmd("tabnew")
    vim.api.nvim_win_set_config(a, { split = "right", win = vim.api.nvim_get_current_win() })
    vim.cmd("tabfirst")
    local util = require("duet.util")
    local win, found = util.code_window()
    return { last = util.last_code_window() or vim.NIL, other_tab = win == a, found = found }
  ]])
  eq(got, { last = vim.NIL, other_tab = false, found = false })
end

-- #190: `:copen` enters its window while it still shows the code buffer, so that window is
-- recorded as a code window before the list replaces it.
T["a quickfix window opened from a code window does not hide it"] = function()
  local got = child.lua([[
    vim.cmd.edit("a.lua")
    local a = vim.api.nvim_get_current_win()
    vim.cmd("belowright split b.lua")
    local b = vim.api.nvim_get_current_win()
    _G.s = assert(require("duet.terminal").ensure())
    vim.cmd("copen")
    local util = require("duet.util")
    local win, found = util.code_window()
    return { qf = vim.bo.buftype, last = util.last_code_window() == b, win = win == b, found = found, a = a ~= b }
  ]])
  eq(got, { qf = "quickfix", last = true, win = true, found = true, a = true })
end

T["last_selection()"] = MiniTest.new_set({
  parametrize = {
    { "none yet", {}, vim.NIL },
    { "line-wise", { "2G", "V", "j", "<Esc>" }, { start_line = 2, end_line = 3, mode = "line" } },
    {
      "character-wise",
      { "2G", "3|", "v", "j", "<Esc>" },
      { start_line = 2, end_line = 3, mode = "char", start_col = 3, end_col = 3 },
    },
    {
      "block-wise",
      { "2G", "2|", "<C-v>", "j", "l", "<Esc>" },
      { start_line = 2, end_line = 3, mode = "block", start_col = 2, end_col = 3 },
    },
    {
      "a block made with $ ends at its last line's end",
      { "2G", "2|", "<C-v>", "j", "$", "<Esc>" },
      { start_line = 2, end_line = 3, mode = "block", start_col = 2, end_col = 6 },
    },
    {
      "lines deleted since are dropped",
      { "8G", "V", "2j", "<Esc>", ":9,$d<CR>" },
      { start_line = 8, end_line = 8, mode = "line" },
    },
  },
})

T["last_selection()"]["%s"] = function(_, keys, want)
  child.lua([[vim.cmd.edit("a.lua")]])
  if #keys > 0 then
    child.type_keys(unpack(keys))
  end
  eq(child.lua_get([[require("duet.context").last_selection(0)]]), want)
end

return T
