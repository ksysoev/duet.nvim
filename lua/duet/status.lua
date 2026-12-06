---@brief Agent status: what each session's agent is doing, for a statusline and notifications.
--- An agent with `capabilities.status` reports status events through duet's hook `status`
--- (`bridge/hook.lua`; Claude Code runs it on its prompt, stop and notification events), which its
--- adapter's `read_status` reads: it took a prompt (busy), ended its turn (done), asks the user
--- something (needs you) or waits for a prompt (idle). Before its first report, and for an agent
--- without the capability, the status is the session's lifecycle: starting, running or exited.
--- A done the user has seen (the terminal shown in the current tab) turns idle. A done or needs you
--- while the terminal is not shown in the current tab notifies once. Each change runs the listeners
--- of "changed" (M.on()) and the autocmd `User DuetStatus`; a turn's start and end run those of
--- "turn_started" and "turn_ended" (a send through duet starts a turn too). See |duet-status|.

local M = {}

---A session's status: its lifecycle state, or what its agent reported last.
---@alias duet.Status "starting"|"running"|"idle"|"busy"|"needs_you"|"done"|"exited"

---What a listener of M.on() gets.
---@class duet.StatusEventData
---@field session_id string
---@field agent string the agent's name
---@field root string the session's project root
---@field status duet.Status the session's status now
---@field source? "agent"|"send" what started a turn (turn_started only): the agent's report, or a send

---What the module keeps of a session.
---@class duet.status.State
---@field reported? duet.StatusEvent the agent's last report (a done the user saw: idle)
---@field turn boolean the agent is in a turn: from a busy report or a send, until a done or idle

-- Each session's state, while the session is around.
---@type table<duet.Session, duet.status.State>
local states = setmetatable({}, { __mode = "k" })

---@alias duet.status.Event "changed"|"turn_started"|"turn_ended"

---@class duet.status.Listener
---@field fn fun(data: duet.StatusEventData)
---@field off? boolean

---@type table<duet.status.Event, duet.status.Listener[]>
local listeners = { changed = {}, turn_started = {}, turn_ended = {} }

---@type integer|nil
local augroup

-- The statusline's icon, before the text.
M.ICON = "󰚩 "

-- The text of each status.
local LABELS = {
  starting = "starting",
  running = "running",
  idle = "idle",
  busy = "busy",
  needs_you = "needs you",
  done = "done",
  exited = "exited",
}

-- The highlight group of each status (`default = true` links, see define_highlights()).
---@type table<duet.Status, string>
M.HL = {
  starting = "DuetStatusStarting",
  running = "DuetStatusRunning",
  idle = "DuetStatusIdle",
  busy = "DuetStatusBusy",
  needs_you = "DuetStatusNeedsYou",
  done = "DuetStatusDone",
  exited = "DuetStatusExited",
}

-- The group each highlight group links to.
local HL_LINKS = {
  DuetStatusStarting = "Comment",
  DuetStatusRunning = "Comment",
  DuetStatusIdle = "Comment",
  DuetStatusBusy = "DiagnosticInfo",
  DuetStatusNeedsYou = "DiagnosticWarn",
  DuetStatusDone = "DiagnosticOk",
  DuetStatusExited = "DiagnosticError",
}

-- The notification of each status that notifies.
local NOTICES = {
  needs_you = "%s: needs your input",
  done = "%s: done",
}

local function define_highlights()
  for group, link in pairs(HL_LINKS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---The state the module keeps of `session`, made on first use.
---@param session duet.Session
---@return duet.status.State
local function state_of(session)
  local state = states[session]
  if not state then
    state = { turn = false }
    states[session] = state
  end
  return state
end

---The session's status: "exited" once the agent no longer runs (or the session was released), else
---what its agent reported last, else its lifecycle state ("starting" or "running").
---@param session duet.Session
---@return duet.Status
function M.get(session)
  local lifecycle = session:state()
  if lifecycle ~= "starting" and lifecycle ~= "running" then
    return "exited"
  end
  local state = states[session]
  if state and state.reported then
    return state.reported
  end
  return lifecycle == "starting" and "starting" or "running"
end

---Run the listeners of `event` with the session's data, each under pcall (an error is logged).
---"changed" also runs the autocmd `User DuetStatus` and redraws the statuslines.
---@param event duet.status.Event
---@param session duet.Session
---@param source? "agent"|"send"
local function emit(event, session, source)
  ---@type duet.StatusEventData
  local data = {
    session_id = session.id,
    agent = session.agent.name,
    root = session.root,
    status = M.get(session),
    source = source,
  }
  -- A copy: a listener may add or remove listeners.
  for _, listener in ipairs(vim.list_slice(listeners[event])) do
    if not listener.off then
      local ok, err = pcall(listener.fn, vim.deepcopy(data))
      if not ok then
        require("duet.log").error("status: a %s listener failed: %s", event, err)
      end
    end
  end
  if event ~= "changed" then
    return
  end
  local ok, err = pcall(vim.api.nvim_exec_autocmds, "User", { pattern = "DuetStatus", data = data, modeline = false })
  if not ok then
    require("duet.log").error("status: User DuetStatus failed: %s", err)
  end
  pcall(vim.cmd.redrawstatus, { bang = true })
end

---Turn each running session whose agent's last report is a done shown in the current tab idle:
---the user has seen it.
local function check_seen()
  for session, state in pairs(states) do
    if state.reported == "done" and session:is_running() and session:is_visible() then
      state.reported = "idle"
      emit("changed", session)
    end
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.status", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWinEnter", "TabEnter", "WinEnter" }, {
    group = augroup,
    desc = "duet: a done the user sees is idle",
    callback = function()
      vim.schedule(check_seen)
    end,
  })
end

---Take a status event of the session's agent: its turn starts on a busy and ends on a done or an
---idle; a done shown in the current tab is idle at once (seen). On a change, the listeners of
---"changed" run, and a done or needs you while the terminal is not shown in the current tab
---notifies. An event the agent does not report (its `capabilities.status`) is ignored.
---@param session duet.Session
---@param event duet.StatusEvent
function M.report(session, event)
  local log = require("duet.log")
  if not require("duet.agents").reports(session.agent, event) then
    log.debug("status: session %s: %s does not report %s: ignored", session.id, session.agent.name, event)
    return
  end
  ensure_autocmds()
  local before = M.get(session)
  local state = state_of(session)
  local turn = nil
  if event == "busy" and not state.turn then
    turn = "turn_started"
  elseif (event == "done" or event == "idle") and state.turn then
    turn = "turn_ended"
  end
  if turn then
    state.turn = turn == "turn_started"
  end
  local visible = session:is_visible()
  state.reported = (event == "done" and visible) and "idle" or event
  log.debug("status: session %s: %s (%s)", session.id, state.reported, event)
  if turn then
    emit(turn, session, turn == "turn_started" and "agent" or nil)
  end
  local now = M.get(session)
  if now == before then
    return
  end
  emit("changed", session)
  local notice = NOTICES[now]
  if notice and not visible then
    require("duet.util").notify(notice:format(session.agent.name))
  end
end

---Run the hook `status` (duet.broker's, from the agent through `bridge/hook.lua`): the status
---event in the payload, read by the session's adapter (duet.agents.read_status()), reported. A
---session that is unknown or no longer runs, or a payload with no status, is ignored (logged).
---Never fails: the agent does not wait for the hook.
---@param payload any the hook's payload
---@param req duet.broker.Request
---@return duet.broker.HookResult
function M.hook(payload, req)
  local log = require("duet.log")
  local ok, err = pcall(function()
    local session = require("duet.terminal").get(req.session_id)
    if not session or not session:is_running() then
      log.debug("status: no running session %s: ignored", tostring(req.session_id))
      return
    end
    local event, read_err = require("duet.agents").read_status(session.agent, payload)
    if not event then
      log.debug("status: session %s: %s", session.id, read_err)
      return
    end
    M.report(session, event)
  end)
  if not ok then
    log.error("status: the hook failed: %s", err)
  end
  return { exit_code = 0 }
end

---A send through duet has written Enter: a turn starts, unless the session is in one. An agent
---that cannot report its turn's end (no `done` in its `capabilities.status`) starts one on every
---send. The status does not change: the agent reports it.
---@param session duet.Session
function M.sent(session)
  if require("duet.agents").reports(session.agent, "done") then
    local state = state_of(session)
    if state.turn then
      return
    end
    state.turn = true
  end
  emit("turn_started", session, "send")
end

---Log, at debug level, a status that disagrees with the screen a send has read: busy or needs you
---while the screen is ready for input, idle or done while it is not. Nothing else: the send goes
---on as the screen says.
---@param session duet.Session
---@param screen duet.ScreenState
function M.check_ready(session, screen)
  local state = states[session]
  if not state or not state.reported then
    return
  end
  local busy = state.reported == "busy" or state.reported == "needs_you"
  if busy == screen.ready then
    require("duet.log").debug(
      "session %s: status %s, screen ready=%s",
      session.id,
      state.reported,
      tostring(screen.ready)
    )
  end
end

---Listen to the status of every session: `fn` runs on each `event`, "changed" (a session's status
---changed), "turn_started" or "turn_ended", with the session's data. Throws on an unknown event.
---@param event duet.status.Event
---@param fn fun(data: duet.StatusEventData)
---@return fun() off stops `fn` at once
function M.on(event, fn)
  local list = listeners[event]
  if not list then
    error(("status: unknown event %s"):format(vim.inspect(event)), 2)
  end
  vim.validate("fn", fn, "function")
  ---@type duet.status.Listener
  local listener = { fn = fn }
  list[#list + 1] = listener
  return function()
    listener.off = true
    for i, item in ipairs(list) do
      if item == listener then
        table.remove(list, i)
        break
      end
    end
  end
end

---@class duet.StatusTextOpts
---@field icons? boolean the icon before the text (default true)
---@field highlight? boolean wrap the text in its highlight group, for 'statusline'

---The statusline text of `status`: the icon and its text (e.g. `󰚩 needs you`), and its
---highlight group.
---@param status duet.Status
---@param opts? duet.StatusTextOpts
---@return string text
---@return string hl the highlight group
function M.text(status, opts)
  opts = opts or {}
  local label = LABELS[status] or status
  local text = opts.icons == false and label or (M.ICON .. label)
  local hl = M.HL[status] or M.HL.running
  if opts.highlight then
    text = ("%%#%s#%s%%*"):format(hl, text)
  end
  return text, hl
end

define_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("duet.status.highlights", { clear = true }),
  desc = "duet: the status highlight groups",
  callback = define_highlights,
})

return M
