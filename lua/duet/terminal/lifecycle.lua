---@brief What a request for an agent's session does in each state of the session (pure).
--- `duet.terminal` reads the session's state (Session:state()) and carries out the decision:
--- open, toggle, ensure and send all go through decide().

local M = {}

---A session's lifecycle state (see Session:state()):
--- - "starting": the agent runs, and its TUI has not been ready for input yet
--- - "running": the agent runs, and its TUI has been ready for input
--- - "exited": the agent exited, and its terminal has not been seen since
--- - "exited_seen": the agent exited, and its terminal has been seen since
--- - "released": duet let go of the session (stopped, wiped, or replaced by a restart)
---@alias duet.SessionState "starting"|"running"|"exited"|"exited_seen"|"released"

---A session's state as decide() takes it: "none" when there is no session.
---@alias duet.SessionLookup duet.SessionState|"none"

---A request for the agent's session of a project:
--- - "open": `:Duet open`, start or show the session and focus it
--- - "toggle": `:Duet toggle`, hide the session if it is shown, else as "open"
--- - "ensure": a running session for the caller, focus does not move
--- - "send": as "ensure", and a session it starts or restarts is shown (duet.send())
---@alias duet.SessionRequest "open"|"toggle"|"ensure"|"send"

---What to do:
--- - act "keep": use the session as it is
--- - act "start": start a new session (there is none, or it was released)
--- - act "restart": start a new session in place of the exited one
--- - act "hide": hide the session's window
--- - act "fail": the agent exited and its output has not been seen: show it, then fail
--- - show "focus": then show the session and move the cursor into it
--- - show "show": then show the session; focus does not move
---@class duet.SessionDecision
---@field act "keep"|"start"|"restart"|"hide"|"fail"
---@field show? "focus"|"show"

-- What each request does in each state, when the session is not shown or the request does
-- not care (toggle on a shown session hides it, see decide()).
---@type table<duet.SessionRequest, table<duet.SessionState, duet.SessionDecision>>
local DECISIONS = {
  open = {
    none = { act = "start", show = "focus" },
    released = { act = "start", show = "focus" },
    starting = { act = "keep", show = "focus" },
    running = { act = "keep", show = "focus" },
    -- Shown, so the agent's last output can be read.
    exited = { act = "keep", show = "focus" },
    exited_seen = { act = "restart", show = "focus" },
  },
  ensure = {
    none = { act = "start" },
    released = { act = "start" },
    starting = { act = "keep" },
    running = { act = "keep" },
    exited = { act = "fail", show = "show" },
    exited_seen = { act = "restart" },
  },
  send = {
    none = { act = "start", show = "show" },
    released = { act = "start", show = "show" },
    -- A running session is used where it is, shown or hidden.
    starting = { act = "keep" },
    running = { act = "keep" },
    exited = { act = "fail", show = "show" },
    exited_seen = { act = "restart", show = "show" },
  },
}
DECISIONS.toggle = DECISIONS.open

---What `request` does to a session in `state`. Pure.
---@param request duet.SessionRequest
---@param state duet.SessionLookup
---@param visible boolean the session is shown in the current tab
---@return duet.SessionDecision
function M.decide(request, state, visible)
  local by_state = DECISIONS[request]
  assert(by_state, ("lifecycle: unknown request %s"):format(tostring(request)))
  local decision = by_state[state]
  assert(decision, ("lifecycle: unknown state %s"):format(tostring(state)))
  if request == "toggle" and visible and state ~= "none" and state ~= "released" then
    return { act = "hide" }
  end
  -- A copy: the tables above are shared (toggle is open).
  return { act = decision.act, show = decision.show }
end

return M
