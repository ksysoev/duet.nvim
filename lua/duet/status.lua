---@brief Agent status: what each session's agent is doing, for a statusline and notifications.
--- An agent with `capabilities.status` reports status events through duet's hook `status`
--- (`bridge/hook.lua`; Claude Code runs it on its prompt, stop and notification events), which its
--- adapter's `read_status` reads: it took a prompt (busy), ended its turn (done), asks the user
--- something (needs you) or waits for a prompt (idle). Before its first report, and for an agent
--- without the capability, the status is the session's lifecycle: starting, running or exited.
--- A done the user has seen (the terminal shown in the current tab while Neovim has focus) turns
--- idle. A done not seen so notifies once; a needs you while the terminal is not shown in the
--- current tab notifies, each one. Focus is one flag per editor, from FocusLost and FocusGained
--- (tracked once this module has loaded: duet.terminal loads it when a session starts); Neovim
--- starts focused, so a terminal that reports no focus counts as focused. Each change runs the
--- listeners of "changed" (M.on()) and the autocmd `User DuetStatus`, and so does a change of the lifecycle
--- (duet.terminal calls M.lifecycle() on the first ready read, the exit and the release); a turn's
--- start and end run those of "turn_started" and "turn_ended" (a send through duet starts a turn
--- too; an exit ends one). Each hook runs in a process of its own, so two reports close together
--- may arrive in the other order: a report whose hook started before the last one applied is
--- dropped. An agent whose hook `status` is wired and that reports done but not busy, or whose
--- busy needs the user's trust (`capabilities.status_trust`) and has not come in this session yet
--- (Codex: its `notify` at the end of a turn, its hooks only once the user trusts them), is busy
--- from a send through duet until its done. A done of the turn whose done applied last (the
--- adapter's read_turn: Codex's Stop hook and its `notify`) is dropped: one done, one
--- notification per turn. A payload of the hook also gives the session the agent's conversation
--- id (`session.conversation_id`, the adapter's read_conversation). An interrupt by the user runs
--- no hook (Claude Code's Esc), so
--- while a status is busy or needs you and the adapter reads from the screen whether the agent
--- works (`capabilities.screen_busy`, duet.ScreenState's `busy`), the screen is read every
--- `status.screen_check_ms` (at most once per event-loop turn, Session:read_once()): two ready reads
--- in a row that show no work turn busy into idle and end the turn, with no notification. A needs
--- you ends so only once a read after it saw the screen not ready (its dialog): the first read is
--- on the next loop turn, and while the screen shows ready and the agent working (an agent may
--- report a needs you mid-turn before it draws its dialog), the dialog stays pending however long
--- it takes, the check reading every DIALOG_READ_MS until DIALOG_WAIT_MS after the report, then
--- every `status.screen_check_ms`; a needs you whose read shows ready and no work stays. Two known
--- limits, as a read can't tell a dialog from another screen: any not-ready read counts as the
--- dialog (a picker or a focus change the user brings up before the agent draws it, which then
--- shows on a busy once two reads show the agent working), and a ready read with no work or
--- `busy` nil (can't tell) in that window leaves the needs you until the agent's next report. A needs
--- you whose dialog a read has seen turns busy once two ready reads in a row show the agent working
--- (the user answered the dialog, and the agent runs the tool), with no notification, in the turn
--- (one starts if the session is in none); the check goes on as for any busy. The check runs only while the status is busy
--- or needs you. A hook that started before the first of the two reads that changed the status
--- (to idle or to busy) and arrives after the change applies as usual if it is a done or an idle,
--- and is dropped if it is a busy or a needs you (it would bring back what the screen ended, or a
--- needs you the user has answered). While duet itself asks the user a question for the session
--- (duet.ask, M.ask()), its status is needs you whatever the agent reports: a mask over the
--- agent's own status, which the screen check and the reports go on reading underneath. See
--- |duet-status|.

local M = {}

---A session's status: its lifecycle state, or what its agent reported last.
---@alias duet.Status "starting"|"running"|"idle"|"busy"|"needs_you"|"done"|"exited"

---What a listener of M.on() gets.
---@class duet.StatusEventData
---@field session_id string
---@field agent string the agent's name
---@field root string the session's project root
---@field side? string what a side session belongs to (duet.Session.side); nil for the project's session
---@field status duet.Status the session's status now
---@field source? "agent"|"send" what started a turn (turn_started only): the agent's report, or a send

---@class duet.StatusReportOpts
---@field at? number when the report's hook started (vim.uv.hrtime(): the request's `started`, the
---event's time from its spawner or the hook bridge's start, bridge/hook_time.lua); a report older
---than the last one applied is dropped. Nil: applied.
---@field turn? string the agent's turn the report belongs to (duet.agents.read_turn()): a done of
---the turn whose done applied last is dropped. Nil: applied.

---What the module keeps of a session.
---@class duet.status.State
---@field reported? duet.StatusEvent the agent's last report (a done the user saw: idle)
---@field turn boolean the agent is in a turn: from a busy report or a send, until a done or idle
---@field emitted? duet.Status the status the last "changed" gave
---@field at? number when the hook of the last report applied started (its `at`), if it gave one
---@field conversation_at? number when the hook of the last payload that gave the conversation id started
---@field check? duet.Poll the screen check while the status is busy or needs you (see sync_check)
---@field check_pending? boolean the check reads at DIALOG_READ_MS (a needs you's dialog pending,
---  within DIALOG_WAIT_MS of the report)
---@field quiet integer ready reads in a row that showed no work, since the last busy or needs you
---@field quiet_at? number when the first of those reads ran (vim.uv.hrtime()), nil while quiet is 0
---@field working integer ready reads in a row that showed the agent working, since a needs you's
---  dialog was seen (see answered)
---@field working_at? number when the first of those reads ran (vim.uv.hrtime()), nil while working is 0
---@field dialog? "pending"|"seen"|"none" a needs you's dialog: no read has seen the screen not ready
---  since the report (pending), one has (seen), or a ready read showed no work first (none: the
---  screen check does not end it)
---@field dialog_at? number when the last needs you applied (vim.uv.hrtime())
---@field done_turn? string the turn of the last done applied that gave one (its `turn`)
---@field busy_reported? boolean the agent has reported a busy (from its hook) that started a turn in this session
---@field asking? integer the questions duet asks the user for the session now (M.ask()): its status is needs you
---@field stale_at? number when the first read of the run that last changed a status ran (vim.uv.hrtime(),
---  its quiet_at or working_at): a busy or needs you whose hook started before it is dropped

-- Each session's state, while the session is around: a weak table, never a field of the session.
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

-- Neovim has focus: false from a FocusLost until a FocusGained. One flag per editor (a terminal
-- reports no focus per tab or window); true until a FocusLost, as Neovim starts focused.
local focused = true

-- The statusline's icon, before the text.
M.ICON = "󰚩 "

-- How many ready reads in a row that show no work end a busy or needs you.
local QUIET_READS = 2

-- How many ready reads in a row that show the agent working turn a needs you whose dialog was seen
-- busy: two, as for QUIET_READS, so a frame while the dialog closes does not count.
local WORKING_READS = 2

-- How long after a needs you the check reads its pending dialog at DIALOG_READ_MS, in ms: an
-- agent may report a needs you mid-turn before it draws its dialog, mostly within this. A read
-- that sees the screen ready and the agent working (`busy` true) keeps the dialog pending however
-- long it takes; past this the check reads at the usual `status.screen_check_ms`.
local DIALOG_WAIT_MS = 1000

-- The interval of the screen check while a needs you's dialog is pending, until DIALOG_WAIT_MS
-- after the report, in ms: short, so a read sees the dialog before the user can dismiss it.
local DIALOG_READ_MS = 100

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
    state = { turn = false, quiet = 0, working = 0 }
    states[session] = state
  end
  return state
end

---The agent's own status of the session (without duet's question, M.ask()): "exited" once the
---agent no longer runs (or the session was released), else what its agent reported last, else
---its lifecycle state ("starting" or "running").
---@param session duet.Session
---@return duet.Status
local function own(session)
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

---The session's status: "exited" once the agent no longer runs (or the session was released),
---else "needs_you" while duet asks the user a question for it (M.ask()), else what its agent
---reported last, else its lifecycle state ("starting" or "running").
---@param session duet.Session
---@return duet.Status
function M.get(session)
  local status = own(session)
  local state = states[session]
  if status ~= "exited" and state and (state.asking or 0) > 0 then
    return "needs_you"
  end
  return status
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
    side = session.side,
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
  -- No UI (headless): nothing to redraw, and a redraw would write the mode message to stderr.
  if #vim.api.nvim_list_uis() > 0 then
    pcall(vim.cmd.redrawstatus, { bang = true })
  end
end

---Run "changed" when the session's status differs from the one the last "changed" gave.
---@param session duet.Session
---@return boolean changed
local function changed(session)
  local state = state_of(session)
  local now = M.get(session)
  if now == state.emitted then
    return false
  end
  state.emitted = now
  emit("changed", session)
  return true
end

---Whether the session's status is one the screen check ends: busy, or a needs you whose first
---read has not seen the screen ready (see check_screen).
---@param session duet.Session
---@return boolean
local function checked(session)
  local now = own(session)
  return now == "busy" or (now == "needs_you" and state_of(session).dialog ~= "none")
end

---Whether the check reads at DIALOG_READ_MS: a needs you's dialog no read has seen yet, within
---DIALOG_WAIT_MS of the report.
---@param session duet.Session
---@return boolean
local function fast_reads(session)
  local state = state_of(session)
  return own(session) == "needs_you"
    and state.dialog == "pending"
    and (vim.uv.hrtime() - (state.dialog_at or 0)) / 1e6 < DIALOG_WAIT_MS
end

---Whether the running check reads at DIALOG_READ_MS though it should no longer (the wait is
---over, or the dialog no longer pending): it stops, and sync_check starts it again at the usual
---interval.
---@param session duet.Session
---@return boolean
local function slow_down(session)
  return state_of(session).check_pending == true and not fast_reads(session)
end

---Forget the ready reads that showed the agent working: the run starts again.
---@param state duet.status.State
local function reset_working(state)
  state.working = 0
  state.working_at = nil
end

---Forget the ready reads that showed no work, and those that showed the agent working: the runs
---start again.
---@param state duet.status.State
local function reset_quiet(state)
  state.quiet = 0
  state.quiet_at = nil
  reset_working(state)
end

---End a busy or needs you the screen no longer shows: idle, and the end of the turn. No
---notification: the user interrupted the agent. A busy or needs you whose hook started before
---the first quiet read of this run is dropped when it arrives (`stale_at`): one that started
---after it (a prompt sent between the two reads) applies. A done or an idle applies as usual
---(`at` stays the last report's), so a Stop that comes late still notifies.
---@param session duet.Session
local function end_stale(session)
  local state = state_of(session)
  state.reported = "idle"
  state.stale_at = state.quiet_at or vim.uv.hrtime()
  reset_quiet(state)
  require("duet.log").debug("status: session %s: idle (the screen shows no work)", session.id)
  if state.turn then
    state.turn = false
    emit("turn_ended", session)
  end
  changed(session)
end

---Turn a needs you whose dialog was seen busy: the screen shows the agent working, so the user has
---answered the dialog and the agent runs the tool. The turn goes on (one starts, as on a busy
---report, if the session is in none), with no notification. A busy or needs you whose hook started
---before the first working read of this run is dropped when it arrives (`stale_at`, as for
---end_stale): one that started after it (a new dialog) applies, and so does a done or an idle.
---@param session duet.Session
local function answered(session)
  local state = state_of(session)
  state.reported = "busy"
  state.stale_at = state.working_at or vim.uv.hrtime()
  reset_quiet(state)
  require("duet.log").debug("status: session %s: busy (the screen shows work after the dialog)", session.id)
  if not state.turn then
    state.turn = true
    emit("turn_started", session, "agent")
  end
  changed(session)
end

---One read of the screen check (see check_screen), which may throw.
---@param session duet.Session
---@return boolean done the check stops
local function read_screen(session)
  if not checked(session) then
    return true
  end
  local state = state_of(session)
  local screen, err = session:read_once()
  if not screen then
    require("duet.log").debug("status: session %s: screen check: %s", session.id, err)
    return session:ended() ~= nil or slow_down(session)
  end
  if own(session) == "needs_you" and state.dialog == "pending" then
    if not screen.ready then
      -- Its dialog: from now on at the usual interval (sync_check starts the check again). Any
      -- not-ready read counts: a picker or a focus change the user brings up before the agent draws
      -- its dialog is taken for it (a known limit: the screen state doesn't say which it is).
      state.dialog = "seen"
      reset_quiet(state)
      return true
    end
    -- The agent still works (mid-turn: it reported before drawing its dialog): wait for it,
    -- however long it takes (at the usual interval once DIALOG_WAIT_MS is over). A ready read
    -- that shows no work, or can't tell (`busy` nil), decides at once, so a menu the user opens
    -- later is not taken for the dialog; the cost, a known limit: such a read before the agent
    -- draws its dialog leaves the needs you until the agent's next report.
    if screen.busy == true then
      return slow_down(session)
    end
    state.dialog = "none"
    require("duet.log").debug("status: session %s: needs you with no dialog: not checked", session.id)
    return true
  end
  if own(session) == "needs_you" and screen.ready and screen.busy == true then
    -- Its dialog seen, and gone: the agent works.
    state.quiet = 0
    state.quiet_at = nil
    if state.working == 0 then
      state.working_at = vim.uv.hrtime()
    end
    state.working = state.working + 1
    if state.working < WORKING_READS then
      return false
    end
    answered(session)
    return true
  end
  if not screen.ready or screen.busy ~= false then
    reset_quiet(state)
    return false
  end
  reset_working(state)
  if state.quiet == 0 then
    state.quiet_at = vim.uv.hrtime()
  end
  state.quiet = state.quiet + 1
  if state.quiet < QUIET_READS then
    return false
  end
  end_stale(session)
  return true
end

---One read of the screen check: counts the ready reads that show no work, and ends the status at
---the second in a row; a needs you whose dialog was seen also counts the ready reads that show the
---agent working, and turns busy at the second in a row (answered). A needs you counts them only
---once a read after it saw the screen not ready (its dialog: an agent may report the needs you
---after it shows one, or mid-turn before it draws one). While the screen shows ready and the
---agent working (`busy` true), the dialog stays pending, however long it takes; a ready read that shows no work (`busy` false or nil: a
---question in the reply, no dialog) leaves the needs you alone, so a picker or a menu the user
---opens later is not taken for its dialog. A read that fails, or throws (an adapter, or a
---listener of the idle), while the agent runs is logged and the check goes on: the poll never
---sees a throw, which would end it and start it again at each interval. A pending dialog's reads
---run every DIALOG_READ_MS until DIALOG_WAIT_MS after the report, then every
---`status.screen_check_ms` (the check stops at the first read after the wait, failed or not,
---and sync_check starts it again).
---@param session duet.Session
---@return boolean done the check stops
local function check_screen(session)
  local ok, done = pcall(read_screen, session)
  if not ok then
    require("duet.log").debug("status: session %s: screen check failed: %s", session.id, tostring(done))
    reset_quiet(state_of(session))
    return session:ended() ~= nil or slow_down(session)
  end
  return done
end

---Start the screen check while the session's status is busy or needs you and its adapter reads
---from the screen whether the agent works (duet.agents.reads_busy()): a read every
---`status.screen_check_ms` (read when the check starts; every DIALOG_READ_MS while a needs you's
---dialog is pending, within DIALOG_WAIT_MS of the report), the first one interval from now, or with `soon` on the next event-loop turn
---(a running check starts again: a needs you's first read sees its dialog before the user can
---dismiss it; a running check whose interval is no longer the one to use starts again too). Stop
---it otherwise, so no screen is read while the status is anything else.
---@param session duet.Session
---@param soon? boolean
local function sync_check(session, soon)
  local state = state_of(session)
  local running = state.check and state.check:pending()
  if not checked(session) or not require("duet.agents").reads_busy(session.agent) then
    if running then
      state.check:cancel()
    end
    state.check = nil
    return
  end
  -- A needs you's dialog not seen yet, within the wait: the short interval (a check at the other
  -- one starts again).
  local pending = fast_reads(session)
  if running and not soon and state.check_pending == pending then
    return
  end
  if running then
    state.check:cancel()
  end
  local poll
  poll = require("duet.util").poll(nil, function()
    return check_screen(session)
  end, function()
    if state.check == poll then
      state.check = nil
    end
    -- A listener of the idle that ended this check may have reported busy meanwhile: the
    -- check it started saw this one still running.
    sync_check(session)
  end, {
    later = true,
    first_ms = soon and 0 or nil,
    interval_ms = pending and DIALOG_READ_MS or require("duet.config").get().status.screen_check_ms,
    name = "status screen",
  })
  state.check = poll
  state.check_pending = pending
end

---Turn each running session whose agent's last report is a done shown in the current tab idle,
---while Neovim has focus: the user has seen it. Runs on a later turn after BufWinEnter, TabEnter,
---WinEnter, WinClosed (a float over it) and FocusGained.
local function check_seen()
  if not focused then
    return
  end
  local seen = {}
  for session, state in pairs(states) do
    if state.reported == "done" and session:is_running() and session:is_in_view() then
      seen[#seen + 1] = session
    end
  end
  for _, session in ipairs(seen) do
    states[session].reported = "idle"
    changed(session)
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.status", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWinEnter", "TabEnter", "WinEnter", "WinClosed" }, {
    group = augroup,
    desc = "duet: a done the user sees is idle",
    callback = function()
      vim.schedule(check_seen)
    end,
  })
end

---Whether a report is dropped (logged): a busy or needs you whose hook started before the screen
---ended the status (`stale_at`), a report whose hook started before the last applied one's, and a
---done of the turn whose done applied last (`done_turn`), with no busy or needs you applied since.
---@param session duet.Session
---@param state duet.status.State
---@param event duet.StatusEvent
---@param opts? duet.StatusReportOpts
---@return boolean
local function dropped(session, state, event, opts)
  local log = require("duet.log")
  local at = opts and opts.at
  if at and state.stale_at and at < state.stale_at and (event == "busy" or event == "needs_you") then
    log.debug(
      "status: session %s: %s from a hook started before the screen ended the status: dropped",
      session.id,
      event
    )
    return true
  end
  if at and state.at and at < state.at then
    log.debug(
      "status: session %s: %s from a hook started %.1f ms before the last report's: dropped",
      session.id,
      event,
      (state.at - at) / 1e6
    )
    return true
  end
  local turn = opts and opts.turn
  if event == "done" and turn and turn == state.done_turn then
    log.debug("status: session %s: done of turn %s, which ended already: dropped", session.id, turn)
    return true
  end
  return false
end

---Take a status event of the session's agent: its turn starts on a busy and ends on a done or an
---idle; a done shown in the current tab while Neovim has focus is idle at once (seen), and an idle
---keeps a done not seen yet. On a change (from the status the last "changed" gave), the listeners
---of "changed" run. A done not seen notifies (once), and so does each needs you while the
---terminal is not shown in the current tab. An event the agent does not report (its
---`capabilities.status`) is ignored, and so is a report whose `opts.at` is before the last applied one's: a hook that started
---earlier but arrived later (each runs in a process of its own), and a done whose `opts.turn` is
---the last applied done's, with no busy or needs you applied since (dropped()).
---@param session duet.Session
---@param event duet.StatusEvent
---@param opts? duet.StatusReportOpts
function M.report(session, event, opts)
  local log = require("duet.log")
  if not require("duet.agents").reports(session.agent, event) then
    log.debug("status: session %s: %s does not report %s: ignored", session.id, session.agent.name, event)
    return
  end
  local state = state_of(session)
  if dropped(session, state, event, opts) then
    return
  end
  local at = opts and opts.at
  if at then
    state.at = at
  end
  if event == "done" and opts and opts.turn then
    state.done_turn = opts.turn
  elseif (event == "busy" or event == "needs_you") and opts and opts.turn and opts.turn == state.done_turn then
    -- The turn goes on: a done after this one is the turn's again, not a repeat. Another
    -- turn's (a sub-agent's late approval) leaves it: its notify is still a repeat.
    state.done_turn = nil
  end
  if event == "busy" and not state.turn then
    -- Only a busy that starts a turn (the prompt's, not a tool's within a turn the send
    -- started): with some of the agent's hooks not run, a send still makes it busy.
    state.busy_reported = true
  end
  ensure_autocmds()
  local turn = nil
  if event == "busy" and not state.turn then
    turn = "turn_started"
  elseif (event == "done" or event == "idle") and state.turn then
    turn = "turn_ended"
  end
  if turn then
    state.turn = turn == "turn_started"
  end
  local visible = session:is_in_view()
  local seen = visible and focused
  if event == "idle" and state.reported == "done" then
    -- The user has not seen the done yet (seen, it would be idle): it stays until they do.
    event = "done"
  end
  state.reported = (event == "done" and seen) and "idle" or event
  log.debug("status: session %s: %s (%s)", session.id, state.reported, event)
  if event == "busy" or event == "needs_you" then
    reset_quiet(state)
  end
  if event == "needs_you" then
    state.dialog = "pending"
    state.dialog_at = vim.uv.hrtime()
  end
  sync_check(session, event == "needs_you")
  if turn then
    emit(turn, session, turn == "turn_started" and "agent" or nil)
  end
  local is_changed = changed(session)
  local now = own(session)
  -- A done not seen notifies once (focus lost, it is not seen though shown); each needs you not
  -- shown is a new question.
  local notice = NOTICES[now]
  local unseen = (now == "done" and not seen) or (now == "needs_you" and not visible)
  if notice and unseen and (is_changed or now == "needs_you") then
    require("duet.util").notify(notice:format(session:label()))
  end
end

---Run the hook `status` (duet.broker's, from the agent through `bridge/hook.lua`): the agent's
---conversation id in the payload, when it has one (duet.agents.read_conversation()), kept as
---`session.conversation_id`, with whether it has had a turn (a payload that says nothing of it keeps
---what duet knew of the same id), unless its hook started before the one
---that gave the id kept; the status event in the payload, read by the session's adapter
---(duet.agents.read_status()), reported with the request's `started` as its `at` (the hook
---bridge's start), so a stale report is dropped, and its turn (duet.agents.read_turn()), so a
---turn's end the agent reports twice is one done. A session that is unknown or no longer runs, or
---a payload with no status, is ignored (logged).
---Never fails. Async: an agent with background hooks does not wait for it (one that runs it in
---the foreground waits, at most its timeout).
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
    local agents = require("duet.agents")
    local conversation, empty = agents.read_conversation(session.agent, payload)
    local state = state_of(session)
    local late = req.started and state.conversation_at and req.started < state.conversation_at
    if conversation and not late then
      state.conversation_at = req.started or state.conversation_at
      -- A payload that says nothing of a turn (empty nil) keeps what the last one said of this id.
      if empty == nil then
        empty = conversation == session.conversation_id and session.conversation_empty == true
      end
      session.conversation_id, session.conversation_empty = conversation, empty
      log.debug("status: session %s: conversation %s", session.id, conversation)
    end
    local event, read_err = agents.read_status(session.agent, payload)
    if not event then
      log.debug("status: session %s: %s", session.id, read_err)
      return
    end
    M.report(session, event, { at = req.started, turn = agents.read_turn(session.agent, payload) })
  end)
  if not ok then
    log.error("status: the hook failed: %s", err)
  end
  return { exit_code = 0 }
end

---A send through duet has written Enter: a turn starts, unless the session is in one that its
---agent's reports will end. An agent that cannot report its turn's end (no `done` in its
---`capabilities.status`), or that has reported nothing yet, ends the turn of the previous send
---and starts one on every send. The status does not change: the agent reports it, except for
---an agent whose hook `status` is wired (`session.hooks`) and that reports done but not busy, or
---whose busy needs the user's trust (`capabilities.status_trust`) and has not come in this
---session yet (Codex, whose hooks run only once the user trusts them, while its `notify` always
---does): the send makes it busy, and starts a turn unless it is in one; its done ends it.
---A busy report during a turn starts none. A command local to the agent that runs no hook leaves
---the turn open: a known limit.
---@param session duet.Session
function M.sent(session)
  -- This runs a loop turn after the send's Enter: the agent may have exited meanwhile, and its
  -- exit ended any turn (M.lifecycle()).
  if not session:is_running() then
    return
  end
  local state = state_of(session)
  local agents = require("duet.agents")
  if
    vim.list_contains(session.hooks or {}, "status")
    and agents.reports(session.agent, "done")
    and (
      not agents.reports(session.agent, "busy")
      or ((session.agent.capabilities or {}).status_trust == true and not state.busy_reported)
    )
  then
    ensure_autocmds()
    state.reported = "busy"
    -- As a report applied now: a done whose hook started before the send (the previous
    -- turn's, late) is dropped.
    state.at = vim.uv.hrtime()
    require("duet.log").debug("status: session %s: busy (send)", session.id)
    reset_quiet(state)
    sync_check(session)
    if not state.turn then
      state.turn = true
      emit("turn_started", session, "send")
    end
    changed(session)
    return
  end
  -- Turns follow the agent's reports once it has made one: before that its hooks may be off
  -- (a `--settings` of the user's, no bridge).
  local fed = state.reported ~= nil and require("duet.agents").reports(session.agent, "done")
  if state.turn then
    if fed then
      return
    end
    emit("turn_ended", session)
  end
  state.turn = true
  emit("turn_started", session, "send")
end

---Duet asks the user a question for the session (duet.ask): until the returned function runs,
---the session's status is needs you, whatever its agent reports (the agent's reports, and the
---screen check on them, go on underneath). Runs "changed" when the status changes, and notifies
---as a needs you does when the terminal is not in view. Questions held together count: the mask
---ends with the last.
---@param session duet.Session
---@return fun() release ends this hold; once
function M.ask(session)
  local state = state_of(session)
  state.asking = (state.asking or 0) + 1
  ensure_autocmds()
  require("duet.log").debug("status: session %s: needs you (duet asks a question)", session.id)
  if changed(session) and M.get(session) == "needs_you" and not session:is_in_view() then
    require("duet.util").notify(NOTICES.needs_you:format(session:label()))
  end
  local released = false
  return function()
    if released then
      return
    end
    released = true
    state.asking = math.max(0, (state.asking or 1) - 1)
    if state.asking == 0 then
      state.asking = nil
    end
    changed(session)
  end
end

---The session's lifecycle changed (duet.terminal tells): it was ready for the first time, it
---exited or it was released. Runs "changed" when its status changed, and "turn_ended" for a turn
---the exit ended.
---@param session duet.Session
function M.lifecycle(session)
  local state = state_of(session)
  sync_check(session)
  if state.turn and M.get(session) == "exited" then
    state.turn = false
    emit("turn_ended", session)
  end
  changed(session)
end

-- The project root of the last cwd asked (M.current()), until the cwd changes.
---@type { cwd: string, root: string }|nil
local root_cache

---The session duet.status() shows: the one in the current buffer, else the most recently used one
---of the current project (as duet.terminal.current(), never a side session), nil without one. Cheap
---enough for every statusline redraw: no root is looked up without such sessions, and the root of
---the cwd is kept until the cwd changes.
---@return duet.Session|nil
function M.current()
  local terminal = require("duet.terminal")
  local here = terminal.session_of(0)
  if here and not here.side then
    return here
  end
  local list = terminal.list({ side = false })
  if #list == 0 then
    return nil
  end
  local cwd = vim.fn.getcwd()
  if not root_cache or root_cache.cwd ~= cwd then
    root_cache = { cwd = cwd, root = terminal.root(cwd) }
  end
  for _, session in ipairs(list) do
    if session.root == root_cache.root then
      return session
    end
  end
  return nil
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
local load_group = vim.api.nvim_create_augroup("duet.status.highlights", { clear = true })
vim.api.nvim_create_autocmd("ColorScheme", {
  group = load_group,
  desc = "duet: the status highlight groups",
  callback = define_highlights,
})
vim.api.nvim_create_autocmd("DirChanged", {
  group = load_group,
  desc = "duet: the status's project root, looked up again",
  callback = function()
    root_cache = nil
  end,
})
vim.api.nvim_create_autocmd("FocusLost", {
  group = load_group,
  desc = "duet: a done is not seen while Neovim has no focus",
  callback = function()
    focused = false
  end,
})
vim.api.nvim_create_autocmd("FocusGained", {
  group = load_group,
  desc = "duet: a done the user sees is idle",
  callback = function()
    focused = true
    vim.schedule(check_seen)
  end,
})

return M
