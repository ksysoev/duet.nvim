-- Acceptance tests of the start-up wait of an adapter without a screen reader (issue #631):
-- `:Duet send` to an agent duet can't read the screen of waits, from the session's start until
-- the agent is first seen ready, for its terminal to draw some output and then go quiet, at
-- most `send.ready_timeout_ms`. The agent is `plain`, an adapter registered with no read_screen
-- (every built-in adapter reads its agent's screen), its `cmd` the generic fake agent's.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

---`text` as one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---Milliseconds since `start` (a vim.uv.hrtime()).
---@param start number
---@return number
local function since(start)
  return (vim.uv.hrtime() - start) / 1e6
end

local T, child = e.new_set()

---Set duet up with `plain` as the agent: an adapter without read_screen, its `cmd` the fake
---agent's and `env` over the fake's, and `config` over that.
---@param env table<string, string>
---@param config? table
local function setup_plain(env, config)
  local fake_env = {
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
  }
  child.lua(
    [[
    local env, config = ...
    h.fake_agent({ name = "plain", cmd = require("duet.agents").get("fake").cmd })
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "plain",
      agents = { plain = { env = env } },
    }, config))
  ]],
    { vim.tbl_extend("force", fake_env, env), config or vim.empty_dict() }
  )
end

---The status of the current session, without its icon (see |duet.status()|).
---@return string
local function status()
  return child.lua("return require('duet').status({ icons = false })")
end

---The child's duet.log ("" before it has one).
---@return string
local function log()
  local file = io.open(child.log_dir .. "/duet.log", "rb")
  if not file then
    return ""
  end
  local text = file:read("*a")
  file:close()
  return text
end

T["a send that starts the agent waits until it has drawn its prompt; nothing is lost"] = function()
  -- The agent draws nothing for a while, and drops what it reads before its prompt shows.
  setup_plain({ FAKE_AGENT_READY_DELAY_MS = "800", FAKE_AGENT_DROP_EARLY = "1" })
  e.cmd(child, "Duet send hello")
  e.wait_for_terminal(child, "echo: hello")
  eq(vim.tbl_contains(e.events(child), "input before ready"), false)
  eq(e.record(child), sent("hello"))
  eq(e.notes(child), {})
end

T["the status is starting until the agent is first seen ready, then running"] = function()
  setup_plain({ FAKE_AGENT_READY_DELAY_MS = "800" })
  e.cmd(child, "Duet")
  eq(status(), "starting")
  eq(
    h.wait(function()
      return status() == "running"
    end, e.TIMEOUT),
    true
  )
end

T["once seen ready, sends go out without waiting; two quick sends arrive in order"] = function()
  setup_plain({ FAKE_AGENT_DROP_EARLY = "1" })
  e.cmd(child, "Duet send one")
  e.wait_for_terminal(child, "echo: one")
  child.lua("vim.cmd('Duet send two'); vim.cmd('Duet send three')")
  e.wait_for_terminal(child, "echo: three")
  eq(e.record(child), sent("one") .. sent("two") .. sent("three"))
  eq(vim.tbl_contains(e.events(child), "input before ready"), false)
  eq(e.notes(child), {})
end

local READY_TIMEOUT_MS = 1500

T["an agent whose output never goes quiet gets the first send after ready_timeout_ms, without an error"] = function()
  setup_plain(
    { FAKE_AGENT_ANIMATE_MS = "50" },
    { send = { ready_timeout_ms = READY_TIMEOUT_MS, on_ready_timeout = "fail" } }
  )
  local t0 = vim.uv.hrtime()
  e.cmd(child, "Duet send hi")
  e.wait_for_terminal(child, "echo: hi")
  eq(since(t0) >= READY_TIMEOUT_MS, true)
  eq(e.record(child), sent("hi"))
  eq(e.notes(child), {})
  eq(log():find("output never quiet for 300 ms after " .. READY_TIMEOUT_MS .. " ms", 1, true) ~= nil, true)
  eq(status(), "running")
end

return T
