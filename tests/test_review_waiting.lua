-- Unit tests of duet.review.waiting (issue #246): a review an agent waits on, answered once,
-- with a fake review session in a child Neovim. A test tool `wait_test` holds its request and
-- opens the fake; the case plays the user (`q`, `O`, `Q`, closing the tab) and the agent
-- (cancel, timeout) through the broker. The real review session is covered by
-- tests/test_tools.lua and tests/e2e/test_request_review.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: `_G.request(sid?)` submits a `wait_test` call (default session "s1") and
-- returns its id and the fake review it opened; `_G.fakes` lists every fake opened.
local PRELUDE = [[
  local waiting = require("duet.review.waiting")
  local broker = require("duet.broker")
  _G.fakes = {}
  _G.handled = {}

  -- A fake duet.review.ReviewSession: the calls waiting makes, and the user's actions on it.
  local function new_fake(hooks)
    local fake = {
      closed = false,
      hooks = hooks,
      on_submit = hooks.on_submit,
      listeners = { handed = {}, discarded = {}, closed = {}, ended = {} },
    }
    fake.exclusive = hooks.exclusive
    function fake:emit(event)
      for _, fn in ipairs(vim.list_extend({}, self.listeners[event])) do
        fn()
      end
    end
    local function teardown(with_close)
      fake.closed = true
      if with_close then
        fake:emit("closed")
      end
      fake:emit("ended")
    end
    fake.view = {
      annotations = function()
        if fake.store_err then
          return nil, fake.store_err
        end
        return {}
      end,
      close = function()
        if fake.cannot_close then
          return nil, "E37"
        end
        teardown(true)
        return true
      end,
      supersede = function()
        fake.superseded = true
      end,
    }
    function fake:end_conversation()
      self.conversation_ended = true
    end
    function fake:set_exclusive(on)
      self.exclusive = on
    end
    function fake:set_on_submit(fn)
      self.on_submit = fn
    end
    function fake:on(event, fn)
      local list = assert(self.listeners[event], event)
      table.insert(list, fn)
      return function()
        for i, f in ipairs(list) do
          if f == fn then
            table.remove(list, i)
            return
          end
        end
      end
    end
    -- The annotations of a revdiff text: one per header, enough for on_submit.
    local function annotations_of(text)
      local list = {}
      for _ in text:gmatch("## ") do
        table.insert(list, { file = "a.lua", side = "+", start_line = 1, text = "" })
      end
      return list
    end
    -- `q`: the view closes first, then on_submit.
    function fake:q(text)
      teardown(false)
      return { self.on_submit(text, annotations_of(text), { final = true, session = self }) }
    end
    -- `O`: on_submit, the view stays.
    function fake:O(text)
      return { self.on_submit(text, annotations_of(text), { final = false, session = self }) }
    end
    -- `Q`: the view closes, then "discarded".
    function fake:Q()
      teardown(false)
      self:emit("discarded")
    end
    -- The tab closed: "closed".
    function fake:close_tab()
      teardown(true)
    end
    return fake
  end

  -- A duet.review.SourceLike with nothing to show: waiting only checks it for a review of the
  -- same annotation store already open (ui.conflict), and the fake session never reads it.
  _G.source = {
    root = "/nowhere",
    scope = function()
      return "wait_test"
    end,
    describe = function(_, cb)
      vim.schedule(function()
        cb({ label = "wait_test" })
      end)
    end,
    files = function(_, cb)
      vim.schedule(function()
        cb({})
      end)
    end,
    old_lines = function(_, _, cb)
      vim.schedule(function()
        cb({})
      end)
    end,
    new_lines = function(_, _, cb)
      vim.schedule(function()
        cb({})
      end)
    end,
    labels = function()
      return "old", "new"
    end,
    real_path = function()
      return nil
    end,
  }

  broker.register_tool({
    name = "wait_test",
    timeout_ms = function(args)
      return args and args.timeout_ms or nil
    end,
    on_timeout = "cancel",
    handler = function(args, req)
      _G.handled[req.id] = true
      if waiting.busy(req.session_id) then
        return nil, "wait_test: busy"
      end
      waiting.hold(req)
      waiting.open(req, {
        name = "wait_test",
        source = _G.source,
        answers = {
          approved = "approved",
          closed = "closed",
          no_store = function(err)
            return "no store: " .. err
          end,
          annotated = args and args.prefix and function(text)
            return args.prefix .. text
          end or nil,
        },
        open = function(hooks)
          if args and args.fail_open then
            return nil, "review: cannot open"
          end
          local fake = new_fake(hooks)
          table.insert(_G.fakes, fake)
          return fake
        end,
      })
    end,
  })

  _G.request = function(sid, args)
    local before = #_G.fakes
    local id = assert(broker.submit(sid or "s1", "wait_test", args or vim.NIL))
    -- The handler runs on the turn after submit.
    assert(_G.wait(function()
      return _G.handled[id]
    end))
    return id, _G.fakes[before + 1]
  end

  _G.settled = function(id)
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end

  _G.note = function()
    return _G.notes[#_G.notes] and _G.notes[#_G.notes].msg
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE)
    end,
    post_case = child.stop,
  },
})

local function state()
  return child.lua_get([[require("duet.review.waiting").state()]])
end

T["q without annotations answers approved, once, and the session no longer waits"] = function()
  local got = child.lua([[
    local id, fake = _G.request()
    local busy = require("duet.review.waiting").busy("s1")
    local first = fake:q("")
    -- Events later, before the agent reads the answer, change nothing.
    fake:emit("closed")
    fake:emit("discarded")
    return { busy, first, _G.settled(id), fake.hooks.exclusive, _G.note() }
  ]])
  eq(got, {
    true,
    { true },
    { state = "done", result = "approved" },
    true,
    "[duet] review: the agent asked for a review: q submits, Q discards",
  })
  eq(state(), { pending = {}, prompting = {} })
end

T["q with annotations answers their text, through the owner's annotated answer"] = function()
  eq(
    child.lua([[
      local id, fake = _G.request()
      fake:q("## a.lua:1 (+)\nwhy?\n")
      local plain = _G.settled(id)
      local id2, fake2 = _G.request("s1", { prefix = "Review:\n" })
      fake2:q("## a.lua:2 (+)\nok\n")
      return { plain, _G.settled(id2) }
    ]]),
    {
      { state = "done", result = "## a.lua:1 (+)\nwhy?\n" },
      { state = "done", result = "Review:\n## a.lua:2 (+)\nok\n" },
    }
  )
end

T["q in a review whose store failed answers no_store"] = function()
  eq(
    child.lua([[
      local id, fake = _G.request()
      fake.store_err = "unreadable"
      fake:q("")
      return _G.settled(id)
    ]]),
    { state = "done", result = "no store: unreadable" }
  )
end

T["Q and closing the tab answer closed"] = function()
  eq(
    child.lua([[
      local id, fake = _G.request()
      fake:Q()
      local discarded = _G.settled(id)
      local id2, fake2 = _G.request()
      fake2:close_tab()
      return { discarded, _G.settled(id2) }
    ]]),
    { { state = "done", result = "closed" }, { state = "done", result = "closed" } }
  )
  eq(state(), { pending = {}, prompting = {} })
end

T["a second request of the same agent session while it waits is refused; another session's is not"] = function()
  local got = child.lua([[
    local id, fake = _G.request()
    local id2 = _G.request()
    local id3, other = _G.request("s2")
    return { _G.settled(id2), other ~= nil, require("duet.review.waiting").state(), require("duet.broker").poll(id).state }
  ]])
  eq(got, {
    { state = "error", result = "wait_test: busy" },
    true,
    { pending = { "s1", "s2" }, prompting = {} },
    "pending",
  })
end

T["the agent's name for the history is the one that asked when the review opened"] = function()
  local got = child.lua([[
    local terminal = require("duet.terminal")
    local sessions = { s1 = { agent = { name = "asker" } } }
    terminal.get = function(id)
      return sessions[id]
    end
    local _, fake = _G.request("s1")
    -- Released before the review ends: the name taken at open stays.
    sessions.s1 = nil
    local released = fake.hooks.agent()
    -- Not registered when the review opened: looked up when asked.
    local _, fake2 = _G.request("s2")
    sessions.s2 = { agent = { name = "later" } }
    return { released, fake2.hooks.agent() }
  ]])
  eq(got, { "asker", "later" })
end

T["the agent cancels: the review stays and q sends a prompt to the agent that asked"] = function()
  local got = child.lua([[
    local id, fake = _G.request()
    require("duet.broker").cancel(id, "user interrupt")
    assert(_G.wait(function()
      return fake.exclusive == false
    end))
    local note = _G.note()
    local st = require("duet.review.waiting").state()
    -- The agent's session "s1" does not exist: the prompt cannot be sent.
    local sent = fake:q("## a.lua:1 (+)\nwhy?\n")
    return { note, st, #fake.listeners.closed + #fake.listeners.discarded == 0, sent, require("duet.review.waiting").state() }
  ]])
  eq(got, {
    "[duet] review: the agent stopped waiting: q sends the annotations as a prompt",
    { pending = {}, prompting = { "s1" } },
    true,
    { vim.NIL, "review: the agent that asked for this review is gone" },
    { pending = {}, prompting = {} },
  })
end

T["the agent that asked has exited: the error of q names it, and :Duet open only for a project's session"] = function()
  local got = child.lua([[
    local terminal = require("duet.terminal")
    local session = { agent = { name = "asker" } }
    terminal.get = function()
      return setmetatable(session, terminal.Session)
    end
    local errs = {}
    for i, side in ipairs({ false, "a review" }) do
      session.side = side or nil
      local id, fake = _G.request("s" .. i)
      require("duet.broker").cancel(id, "user interrupt")
      assert(_G.wait(function()
        return fake.exclusive == false
      end))
      errs[i] = fake:q("## a.lua:1 (+)\nwhy?\n")[2]
    end
    return errs
  ]])
  eq(got, {
    "review: asker, which asked for this review, has exited: :Duet open shows its output",
    "review: asker (side), which asked for this review, has exited",
  })
end

T["q right after the agent cancels, before on_cancel runs, sends a prompt"] = function()
  local got = child.lua([[
    local id, fake = _G.request()
    require("duet.broker").cancel(id, "user interrupt")
    -- The same turn: on_cancel runs on the next one.
    local sent = fake:q("## a.lua:1 (+)\nwhy?\n")
    local note = _G.note()
    -- The cancel frees the session on the next turn; the review, already gone, says nothing more.
    assert(_G.wait(function()
      return not require("duet.review.waiting").busy("s1")
    end))
    return { sent, fake.exclusive, note == _G.note(), require("duet.review.waiting").state() }
  ]])
  eq(got, {
    { vim.NIL, "review: the agent that asked for this review is gone" },
    false,
    true,
    { pending = {}, prompting = {} },
  })
end

T["the agent's timeout: the review stops waiting, as after a cancel"] = function()
  local got = child.lua([[
    local id, fake = _G.request("s1", { timeout_ms = 100 })
    local poll = _G.settled(id)
    assert(_G.wait(function()
      return fake.exclusive == false
    end))
    return { poll, _G.note(), require("duet.review.waiting").state() }
  ]])
  eq(got, {
    { state = "cancelled", result = "timeout" },
    "[duet] review: the agent stopped waiting: q sends the annotations as a prompt",
    { pending = {}, prompting = { "s1" } },
  })
end

T["O with annotations answers the agent; later q sends a prompt"] = function()
  local got = child.lua([[
    local id, fake = _G.request()
    local empty = fake:O("")
    local still = require("duet.broker").poll(id).state
    local handed = fake:O("## a.lua:1 (+)\nwhy?\n")
    local poll = _G.settled(id)
    local note = _G.note()
    local st = require("duet.review.waiting").state()
    -- The agent stopped waiting since: q goes to the prompt (no session "s1": it fails).
    local sent = fake:q("## a.lua:2 (+)\nmore\n")
    return { empty, still, handed, poll, note, st, fake.exclusive, sent }
  ]])
  eq(got, {
    { true },
    "pending",
    { true },
    { state = "done", result = "## a.lua:1 (+)\nwhy?\n" },
    "[duet] review: annotations sent to the agent; q now sends further annotations as a prompt",
    { pending = {}, prompting = { "s1" } },
    false,
    { vim.NIL, "review: the agent that asked for this review is gone" },
  })
end

T["the session's next request closes the review it no longer waits for, or supersedes it"] = function()
  local got = child.lua([[
    local id, first = _G.request()
    first:O("## a.lua:1 (+)\nwhy?\n")
    _G.settled(id)
    local id2, second = _G.request()
    local closed_note = _G.note()
    local first_closed = first.closed
    second:O("## a.lua:1 (+)\nagain\n")
    _G.settled(id2)
    second.cannot_close = true
    local _, third = _G.request()
    local superseded_note = _G.note()
    return {
      first_closed,
      closed_note,
      superseded_note,
      { second.superseded, second.conversation_ended },
      second:q("## x\n"),
      require("duet.review.waiting").state(),
      third ~= nil,
    }
  ]])
  eq(got, {
    true,
    "[duet] review: the agent asked for a review (the earlier one is closed): q submits, Q discards",
    "[duet] review: the agent asked for a review (the earlier one is superseded: its q sends nothing): q submits, Q discards",
    { true, true },
    { vim.NIL, "review: superseded by a newer review of the agent" },
    { pending = { "s1" }, prompting = {} },
    true,
  })
end

T["another review of the same changes in the way: rejected, the session free before the notice"] = function()
  local got = child.lua([[
    local ui = require("duet.review.ui")
    local in_way = { exclusive = true }
    ui.conflict = function()
      return "review: an agent waits for a review of the same changes or document in tab 2: finish it first", in_way
    end
    -- The notice runs code: the session may ask again from it.
    local busy_at_notice
    local util = require("duet.util")
    local notify = util.notify
    util.notify = function(...)
      busy_at_notice = require("duet.review.waiting").busy("s1")
      return notify(...)
    end
    local id = _G.request()
    local exclusive = _G.settled(id)
    util.notify = notify
    in_way.exclusive = false
    local id2 = _G.request()
    return { exclusive, busy_at_notice, _G.settled(id2), _G.note(), #_G.fakes }
  ]])
  eq(got, {
    {
      state = "error",
      result = "wait_test: the user is reviewing the same changes or document for another agent; ask them to finish that review, then call again",
    },
    false,
    {
      state = "error",
      result = "wait_test: the user has another review of the same changes or document open; ask them to close it, then call again",
    },
    "[duet] review: the agent's review could not open: an agent waits for a review of the same changes or document in tab 2: finish it first",
    0,
  })
end

T["a review that cannot open rejects the request and the session no longer waits"] = function()
  eq(
    child.lua([[
      local id = assert(require("duet.broker").submit("s1", "wait_test", { fail_open = true }))
      return _G.settled(id)
    ]]),
    { state = "error", result = "wait_test: cannot open" }
  )
  eq(state(), { pending = {}, prompting = {} })
end

T["reject() before the review opens frees the session"] = function()
  eq(
    child.lua([[
      local waiting = require("duet.review.waiting")
      local broker = require("duet.broker")
      broker.register_tool({
        name = "reject_test",
        handler = function(_, req)
          waiting.hold(req)
          _G.busy_after_hold = waiting.busy(req.session_id)
          waiting.reject(req, "reject_test: no changes")
        end,
      })
      local id = assert(broker.submit("s1", "reject_test", vim.NIL))
      return { _G.settled(id), _G.busy_after_hold, waiting.busy("s1") }
    ]]),
    { { state = "error", result = "reject_test: no changes" }, true, false }
  )
end

return T
