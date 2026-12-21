-- Unit and integration tests of the hook `ask_user` (duet.ask.hook): the built-in hook through the
-- broker (submit "hook:ask_user", then poll) in a child Neovim, with a fake agent (`cat`) in the
-- terminal that reads and answers in Claude's formats, so the hook comes from a real session. The
-- hook bridge, Claude's settings and the keys over the agent's terminal are covered by
-- tests/e2e/test_ask_hook.lua; Claude's formats by tests/test_agents_claude.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { post_case = child.stop } })

-- In the child: a session of the fake agent (`_G.s`), `_G.hook(payload, session_id?)`, which
-- submits the hook `ask_user` and returns the request id, `_G.poll_of(id)`, which waits until it
-- settles, and `_G.popup()`, the lines of the question popup open (nil without one).
local PRELUDE = [[
  local config = ...
  local claude = require("duet.agents.claude")
  h.fake_agent({
    script = "echo READY; exec cat",
    read_questions = claude.read_questions,
    question_answer = claude.question_answer,
  })
  require("duet.ask").IDLE_MS = 50
  require("duet").setup(vim.tbl_deep_extend("force", { agent = "fake", review = { key_guard_ms = 0 } }, config))
  _G.s = assert(require("duet.terminal").open())
  vim.cmd.stopinsert()
  local broker = require("duet.broker")
  _G.hook = function(payload, session_id)
    return assert(broker.submit(session_id or _G.s.id, "hook:ask_user", payload))
  end
  _G.poll_of = function(id)
    local poll
    assert(_G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end))
    return poll
  end
  _G.popup = function()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "duet_ask" then
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end
    end
    return nil
  end
]]

---Start the child with the prelude, `config` over the test's setup.
---@param config? table
local function start(config)
  child.setup()
  child.lua(PRELUDE, { config or vim.empty_dict() })
end

---Wait until the question popup is open and focused.
local function wait_popup()
  if not h.wait(function()
    return child.lua_get("_G.popup() ~= nil and vim.bo.filetype == 'duet_ask'")
  end) then
    error("no question popup", 2)
  end
end

local QUESTION = {
  question = "Which database?",
  header = "Database",
  options = { { label = "Postgres" }, { label = "SQLite" }, { label = "MySQL" } },
  multiSelect = false,
}

-- AskUserQuestion's PreToolUse input (Claude's format: the fake agent reads it with claude's).
local function payload(questions)
  return {
    hook_event_name = "PreToolUse",
    tool_name = "AskUserQuestion",
    tool_input = { questions = questions or { QUESTION } },
  }
end

local NONE = { state = "done", result = { exit_code = 0 } }

---The hook's result decoded: its hookSpecificOutput.
---@param poll table
---@return table
local function output(poll)
  eq({ poll.state, poll.result.exit_code }, { "done", 0 })
  return vim.json.decode(poll.result.stdout).hookSpecificOutput
end

T["an answer allows, with the questions and the answers keyed by the agent's text"] = function()
  start()
  -- A question whose text has a CRLF: duet shows it with "\n", the key stays the agent's.
  local crlf = vim.tbl_extend("force", QUESTION, { question = "Which\r\ncache?", header = "Cache" })
  local id = child.lua_get("_G.hook(...)", { payload({ QUESTION, crlf }) })
  wait_popup()
  child.type_keys("2")
  child.type_keys("3")
  local got = output(child.lua_get("_G.poll_of(...)", { id }))
  eq(got.permissionDecision, "allow")
  eq(
    got.updatedInput,
    { questions = { QUESTION, crlf }, answers = { [QUESTION.question] = "SQLite", [crlf.question] = "MySQL" } }
  )
  eq(child.lua_get("_G.popup()"), vim.NIL)
end

T["Esc denies with the dismissed reason; t hands back with no decision"] = function()
  start()
  local id = child.lua_get("_G.hook(...)", { payload() })
  wait_popup()
  child.type_keys("<Esc>")
  local got = output(child.lua_get("_G.poll_of(...)", { id }))
  eq({ got.permissionDecision, got.permissionDecisionReason }, { "deny", "The user dismissed the question." })

  id = child.lua_get("_G.hook(...)", { payload() })
  wait_popup()
  -- The hand-back key is in the key help on this route.
  -- Wrapped to the popup's width: one line of words.
  local text = table.concat(child.lua_get("_G.popup()"), " "):gsub("%s+", " ")
  eq(text:find("t agent's dialog", 1, true) ~= nil, true)
  child.type_keys("t")
  eq(child.lua_get("_G.poll_of(...)", { id }), NONE)
  eq(child.lua_get("_G.popup()"), vim.NIL)
  eq(child.lua_get("require('duet.ask').busy(_G.s.id)"), false)
end

T["no decision at once: questions off, an unknown session, a malformed payload"] = function()
  start()
  local got = child.lua(
    [[
    local good, bad = ...
    local out = {}
    out.unknown = _G.poll_of(_G.hook(good, "nope"))
    out.bad = _G.poll_of(_G.hook(bad))
    out.no_input = _G.poll_of(_G.hook({ tool_name = "AskUserQuestion" }))
    require("duet").setup(vim.tbl_deep_extend("force", require("duet.config").user_opts(), { ask = { enabled = false } }))
    out.off = _G.poll_of(_G.hook(good))
    return out
  ]],
    { payload(), payload({ vim.tbl_extend("force", QUESTION, { options = { { label = "A" } } }) }) }
  )
  eq(got, { unknown = NONE, bad = NONE, no_input = NONE, off = NONE })
  h.settle(150)
  eq(child.lua_get("_G.popup()"), vim.NIL)
end

T["a question that already waits: no decision for the next, with a warning"] = function()
  start()
  local first = child.lua_get("_G.hook(...)", { payload() })
  wait_popup()
  local second = child.lua_get("_G.hook(...)", { payload() })
  eq(child.lua_get("_G.poll_of(...)", { second }), NONE)
  local notes = child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)")
  eq(#vim.tbl_filter(function(msg)
    return msg:find("ask: a question already waits for you in this session", 1, true) ~= nil
  end, notes), 1)
  child.type_keys("1")
  eq(output(child.lua_get("_G.poll_of(...)", { first })).updatedInput.answers, { [QUESTION.question] = "Postgres" })
end

T["the request cancelled (the hook process gone): the popup closes, the slot is free"] = function()
  start()
  local id = child.lua_get("_G.hook(...)", { payload() })
  wait_popup()
  child.lua("require('duet.broker').cancel(...)", { id })
  if not h.wait(function()
    return child.lua_get("_G.popup() == nil")
  end) then
    error("the popup is still open")
  end
  eq(child.lua_get("require('duet.ask').busy(_G.s.id)"), false)
end

return T
