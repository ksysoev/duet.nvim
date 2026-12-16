-- Acceptance tests of the pi adapter (issue #463), its `cmd` pointed at the fake agent through
-- `agents.pi.cmd`, as a user points it at their pi: `:Duet` starts it with
-- `--append-system-prompt <run dir>/system-prompt.md`, `-e <run dir>/pi/duet.ts` (the extension
-- that registers duet's MCP server) and `--skill <run dir>/skills/<name>`, and the bridge started
-- from the server the extension registers answers `duet_ping`. The hook commands the same
-- extension runs on pi's `input`, `ui_prompt_start`, `ui_prompt_end` and `agent_settled`, with
-- duet's payload as their last argument, report the agent status (#704). The fake runs in its
-- pi-like mode. #705: the adapter reads pi's screen, so a send waits for its input box, not its
-- blank start-up screen nor a dialog, and a busy no report ends (Esc mid-turn) ends once the
-- screen no longer shows the working indicator.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  hooks = {
    post_case = function()
      if current then
        local bridge = current
        current = nil
        bridge:assert_clean()
      end
    end,
  },
})

---Set duet up with pi as the agent, its `cmd` the fake agent's in its pi-like mode.
---`opts.env` goes over the fake's env, `opts.config` over duet's setup.
---@param opts? { env?: table<string, string>, config?: table }
local function setup_pi(opts)
  opts = opts or {}
  local fake_env = {
    FAKE_AGENT_MODE = "pi",
    FAKE_AGENT_RECORD = e.record_path(child),
    FAKE_AGENT_EVENTS = e.events_path(child),
    FAKE_AGENT_INFO = e.info_path(child),
    FAKE_AGENT_PROMPTS = e.prompts_path(child),
  }
  child.lua(
    [[
    local env, config = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup(vim.tbl_deep_extend("force", {
      agent = "pi",
      agents = { pi = { cmd = cmd, env = env } },
    }, config))
  ]],
    { vim.tbl_extend("force", fake_env, opts.env or {}), opts.config or vim.empty_dict() }
  )
end

---The values after each `flag` in `args`.
---@param args string[]
---@param flag string
---@return string[]
local function after(args, flag)
  local values = {}
  for i, arg in ipairs(args) do
    if arg == flag then
      values[#values + 1] = args[i + 1]
    end
  end
  return values
end

---@param path string
---@return integer
local function mode(path)
  return assert(vim.uv.fs_stat(path)).mode % 512
end

---@param path string
---@return string
local function read(path)
  return table.concat(vim.fn.readfile(path), "\n")
end

T["pi gets the system prompt, the MCP server's extension and the skills from the run dir; duet_ping answers pong"] = function()
  setup_pi()
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  eq(session.agent, "pi")
  local info = e.wait_for_info(child)

  -- The system prompt: a file of the user's alone in the run dir.
  local prompt = session.run_dir .. "/system-prompt.md"
  eq(after(info.args, "--append-system-prompt"), { prompt })
  eq(mode(prompt), tonumber("600", 8))
  eq(read(prompt):find("open_file", 1, true) ~= nil, true)

  -- The skills: a directory each in the run dir.
  local skills = after(info.args, "--skill")
  table.sort(skills)
  eq(skills, { session.run_dir .. "/skills/explain" })
  local skill = vim.fn.readfile(skills[1] .. "/SKILL.md")
  eq({ skill[1], skill[2] }, { "---", 'name: "explain"' })
  eq(mode(skills[1] .. "/SKILL.md"), tonumber("600", 8))

  -- The MCP server: an extension in the run dir registers duet's bridge, run by the editor's
  -- Neovim, with its socket and the session.
  local extension = session.run_dir .. "/pi/duet.ts"
  eq(after(info.args, "-e"), { extension })
  eq(mode(extension), tonumber("600", 8))
  local source = read(extension)
  eq(source:find("pi.registerMcpServer(name, server);", 1, true) ~= nil, true)
  eq(source:find('\nconst name = "duet";\n', 1, true) ~= nil, true)
  local server = vim.json.decode(assert(source:match("\nconst server = ([^\n]*);\n")))
  eq(server.exposure, "direct")
  eq(
    vim.list_extend({ server.command }, server.args),
    { child.lua_get("vim.v.progpath"), "-l", vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")) }
  )
  eq(server.timeout, child.lua_get([[require("duet.config").get().tool_timeout_ms]]) / 1000)
  eq({ server.env.NVIM, server.env.DUET_SESSION }, { child.lua_get("vim.v.servername"), session.id })

  -- Start it as pi does, with that environment, and call duet_ping.
  current = e.start_bridge(child, {
    command = vim.list_extend({ server.command }, server.args),
    address = server.env.NVIM,
    session = server.env.DUET_SESSION,
    env = server.env,
  })
  current:initialize()
  current:request(1, "tools/call", { name = "duet_ping", arguments = vim.empty_dict() })
  local result = current:wait_response(1).result
  eq(result.isError, false)
  eq(result.content[1].text, "pong (Neovim " .. child.lua_get("tostring(vim.version())") .. ")")
end

---Run the hook command the extension runs on pi's `event` (its `const hooks = <json>;` line), as
---it runs it: duet's payload of the event (`fields` over `hook_event_name` and `session_id`) as
---its last argument, with the agent's `NVIM`, `DUET_SESSION` and `DUET_LUA_DIR`. Waits until it
---has exited and returns its exit code.
---@param source string the extension's source
---@param env table<string, string> the agent's environment
---@param event string
---@param fields? table
---@param time? string the event's time, as the extension gives it (`DUET_HOOK_TIME`)
---@return integer code
local function pi_hook(source, env, event, fields, time)
  local hooks = vim.json.decode((assert(source:match("\nconst hooks = ([^\n]*);\n"), "no `const hooks`")))
  local found
  for _, hook in ipairs(hooks) do
    if hook.event == event then
      found = hook
    end
  end
  assert(found, "no hook of " .. event)
  local payload = vim.tbl_extend("force", { hook_event_name = event, session_id = "pi-1" }, fields or {})
  local hook_env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR }
  if time then
    hook_env.DUET_HOOK_TIME = time
  end
  local hook = e.start_hook(child, nil, nil, {
    command = vim.list_extend(vim.deepcopy(found.command), { vim.json.encode(payload) }),
    env = hook_env,
  })
  return hook:wait_exit()
end

-- The agent status: the hook commands of duet's extension, run as the extension runs them on
-- pi's events, report busy, needs you, busy and done; a done the user has seen turns idle.
T["pi's extension reports its status: busy, needs you, busy, done, idle"] = function()
  -- No screen check within the case: the fake shows an idle box, which would end the busy.
  setup_pi({ config = { status = { screen_check_ms = 3600 * 1000 } } })
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  local source = read(session.run_dir .. "/pi/duet.ts")
  eq(
    vim.tbl_map(function(hook)
      return hook.event
    end, vim.json.decode(assert(source:match("\nconst hooks = ([^\n]*);\n")))),
    { "input", "agent_settled", "ui_prompt_start", "ui_prompt_end", "session_start" }
  )

  local function wait_status(want)
    local got
    if
      not h.wait(function()
        got = child.lua_get([[require("duet").status({ icons = false })]])
        return got == want
      end, e.TIMEOUT)
    then
      error(("the status is %q, not %q"):format(got, want), 2)
    end
  end

  -- Hidden, so the turn's end stays done.
  e.cmd(child, "Duet close")
  eq(pi_hook(source, info.env, "input", { idle = false }), 0)
  wait_status("busy")
  eq(e.session(child).conversation_id, "pi-1")
  eq(pi_hook(source, info.env, "ui_prompt_start", { idle = false, reason = "ui_prompt", kind = "confirm" }), 0)
  wait_status("needs you")
  eq(pi_hook(source, info.env, "ui_prompt_end", { idle = false, reason = "ui_prompt", kind = "confirm" }), 0)
  wait_status("busy")
  eq(pi_hook(source, info.env, "agent_settled", { idle = true, aborted = false }), 0)
  wait_status("done")
  e.cmd(child, "Duet open")
  wait_status("idle")

  -- An aborted run (Esc) and a new session: idle.
  eq(pi_hook(source, info.env, "input", { idle = false }), 0)
  wait_status("busy")
  eq(pi_hook(source, info.env, "agent_settled", { idle = true, aborted = true }), 0)
  wait_status("idle")
end

-- Each event's hook runs in a process of its own, and two close together may boot in the other
-- order: the extension's DUET_HOOK_TIME orders their reports by the events (#710). Here the later
-- event's hook reaches the editor first; the earlier one, which then arrives, is dropped.
local out_of_order_cases = {
  {
    name = "busy then needs you ends in needs you",
    first = { "input", { idle = false } },
    later = { "ui_prompt_start", { idle = false, reason = "ui_prompt", kind = "confirm" } },
    want = "needs you",
  },
  {
    name = "a prompt that fails at once (input then agent_settled) ends in done",
    first = { "input", { idle = false } },
    later = { "agent_settled", { idle = true, aborted = false } },
    want = "done",
  },
}

for _, case in ipairs(out_of_order_cases) do
  T["two pi events whose hooks arrive in the other order: " .. case.name] = function()
    setup_pi({ config = { status = { screen_check_ms = 3600 * 1000 } } })
    e.cmd(child, "Duet")
    local session = assert(e.session(child))
    local info = e.wait_for_info(child)
    local source = read(session.run_dir .. "/pi/duet.ts")
    -- Hidden, so a done stays done.
    e.cmd(child, "Duet close")
    -- The events a ms apart, both before either hook process starts (one machine, one clock).
    local now = vim.uv.hrtime()
    local first_at, later_at = ("%d"):format(now - 2e6), ("%d"):format(now - 1e6)

    local function status()
      return child.lua_get([[require("duet").status({ icons = false })]])
    end

    -- A hook exits once its report is handled.
    eq(pi_hook(source, info.env, case.later[1], case.later[2], later_at), 0)
    eq(status(), case.want)
    -- The earlier event's report, whose process started after the later one's: dropped.
    eq(pi_hook(source, info.env, case.first[1], case.first[2], first_at), 0)
    eq(status(), case.want)
  end
end

-- #705 -------------------------------------------------------------------------------------

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

---The bytes duet writes to submit `text`: one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---The status of the current session, without its icon.
---@return string
local function status_now()
  return child.lua_get([[require("duet").status({ icons = false })]])
end

-- Criterion 2
T["a send while pi starts up waits for its input box, then lands in it"] = function()
  local ready_file = h.tmp_dir() .. "/ready"
  -- Some output before the box, which then goes quiet: without reading the screen, a send
  -- would go out then.
  setup_pi({ env = { FAKE_AGENT_READY_FILE = ready_file, FAKE_AGENT_PRINT = "pi starts" } })
  e.cmd(child, "Duet")
  e.wait_for_terminal(child, "pi starts")
  e.cmd(child, "Duet send hello")
  -- Past the start-up wait's quiet time: pi's box has not shown.
  h.settle(1000)
  eq(e.record(child), "")
  h.write_file(vim.fs.dirname(ready_file), "ready", "")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), sent("hello"))
  eq(vim.tbl_contains(e.events(child), "input before ready"), false)
  eq(e.notes(child), {})
end

-- Criterion 2
T["a send while an extension's select is open waits until the user answers it"] = function()
  setup_pi({ env = { FAKE_AGENT_ASK = "ask" } })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.cmd(child, "Duet send ask")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Allow?")

  e.cmd(child, "Duet send hello")
  h.settle(300)
  eq(e.record(child), sent("ask"))
  eq(e.prompts(child), { "ask" })

  -- The user answers in the terminal; the send goes on.
  e.wait_for_mode(child, "t")
  e.type(child, "<CR>")
  e.wait_for_event(child, "dialog closed")
  eq(e.wait_for_prompts(child, 2), { "ask", "hello" })
  eq(e.record(child), sent("ask") .. "\r" .. sent("hello"))
  eq(vim.tbl_contains(e.events(child), "paste dropped"), false)
  eq(e.notes(child), {})
end

-- Criterion 2: Esc mid-turn ends the run, but a report can be late or missing (an `input`
-- another extension handles starts no run): the screen ends the busy.
T["Esc while pi works: a busy no report ends turns idle once the indicator is gone"] = function()
  setup_pi({ env = { FAKE_AGENT_WORK = "work" } })
  e.cmd(child, "Duet")
  local session = assert(e.session(child))
  local info = e.wait_for_info(child)
  local source = read(session.run_dir .. "/pi/duet.ts")
  e.wait_for_event(child, "ready")
  e.wait_for_mode(child, "t")
  e.type(child, "work", "<CR>")
  e.wait_for_event(child, "working")
  eq(pi_hook(source, info.env, "input", { idle = false }), 0)
  e.wait_for_terminal(child, "Working")
  -- While the indicator shows, the busy stays: two reads 2 s apart see it.
  h.settle(4500)
  eq(status_now(), "busy")
  e.type(child, "<Esc>")
  e.wait_for_event(child, "interrupted")
  -- No agent_settled: two reads 2 s apart, the first up to 2 s after the Esc (scaled).
  local got
  local idle = h.wait(function()
    got = status_now()
    return got == "idle"
  end, 6000)
  eq({ got, idle }, { "idle", true })
  eq(e.notes(child), {})
end

return T
