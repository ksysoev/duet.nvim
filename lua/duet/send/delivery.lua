---@brief The delivery of one queued send (see duet.send) to the agent's terminal, as a
--- sequence of named steps:
---
---   ready -> paste (one write per loop turn) -> shown -> enter -> settle -> done
---
--- `ready` waits until the agent accepts input, `paste` writes the bracketed paste, `shown`
--- waits until the agent shows it in its input box, `enter` presses Enter and `settle` waits
--- until the agent has taken it in. A send without submit is done after the paste. Each step
--- runs through Delivery:go, which first checks once that the session still runs: one that
--- has ended ends the delivery with the terminal's reason, before anything more is written
--- (once Enter is written, or without submit the whole paste, the item counts as delivered:
--- the next one reports the end).
--- The delivery's state is in its fields; `on_end` is called once.

local M = {}

-- Default timings. Tests inject others through duet.SendOpts.timings.
local DEFAULTS = {
  -- How long the agent may look not ready when Enter is due before duet takes it for a
  -- dialog: a redraw, e.g. after a large paste, can leave the input box off screen for a
  -- while. A real dialog only makes the send fail later.
  -- It is also how long the agent may take to show the paste in its input box (with an
  -- adapter that reads the input box) before duet presses Enter anyway.
  grace_ms = 2000,
  -- With an adapter that reads the input box: how long the agent may take to show that it took
  -- Enter in (its input box changes) before the next send goes on anyway.
  settle_ms = 2000,
}

---Timings of a delivery, each in milliseconds. Internal: for tests, not part of |duet.send()|.
---@class duet.SendTimings
---@field grace_ms? integer how long Enter waits for the paste to show (and for a dialog to go)
---@field settle_ms? integer how long the next send waits for Enter to be taken in

---@class duet.DeliveryOpts
---@field timings? duet.SendTimings over the defaults (see M.timings)

---Sessions told once that their sends go on without reading the screen (see Delivery:ready).
---@type table<duet.Session, true>
local warned = setmetatable({}, { __mode = "k" })

---The default timings, as a copy.
---@return { grace_ms: integer, settle_ms: integer }
function M.timings()
  return vim.deepcopy(DEFAULTS)
end

---@class duet.send.Delivery
---@field session duet.Session
---@field item duet.SendItem
---@field timings { grace_ms: integer, settle_ms: integer }
---@field on_end fun(err?: string, info?: duet.SendInfo)
---@field writes? string[] the paste's writes (see duet.send.writes), set by the first paste step
---@field next_write integer how many of them have been written
---@field reading boolean duet waits on the input box for this item
---@field probe? string the text's probe (see duet.send.probe)
---@field before? string the input box before the paste
---@field box_at_enter? string the input box when Enter went in
---@field seen boolean the paste showed in the box before Enter
---@field blind boolean the agent has never read as ready, and `send.on_ready_timeout` is "send":
---  the delivery goes on without reading the screen (no waits on the box or for a dialog)
---@field last? duet.ScreenState the grace poll's last read
---@field delivered boolean the item is delivered: Enter has been written, or without submit the
---  whole paste
---@field ended boolean on_end has been called
---@field waited_repaint? boolean the ready step has waited for a repaint (see Session:repainting)
local Delivery = {}
Delivery.__index = Delivery

---A delivery of `item` to `session`, not started (see Delivery:go).
---@param session duet.Session
---@param item duet.SendItem
---@param opts? duet.DeliveryOpts
---@param on_end fun(err?: string, info?: duet.SendInfo) called once: with nil once the item is
---  delivered, else with why not (and `info.pasted` when the text was left pasted, not submitted)
---@return duet.send.Delivery
function Delivery.new(session, item, opts, on_end)
  return setmetatable({
    session = session,
    item = item,
    timings = vim.tbl_extend("force", DEFAULTS, opts and opts.timings or {}),
    on_end = on_end,
    next_write = 0,
    reading = false,
    seen = false,
    blind = false,
    delivered = false,
    ended = false,
  }, Delivery)
end

---End the delivery, once.
---@param err? string
---@param info? duet.SendInfo
function Delivery:finish(err, info)
  if self.ended then
    return
  end
  self.ended = true
  self.on_end(err, info)
end

---Run step `step` with `...`, unless the delivery has ended. A session that no longer runs
---ends it instead, with the terminal's reason (without an error once the item is delivered):
---nothing more is written to it. Every step,
---and every callback that goes on with the next one, goes through here.
---@param step "ready"|"paste"|"shown"|"enter"|"settle"|"done"|"fail"
---@param ... any
function Delivery:go(step, ...)
  if self.ended then
    return
  end
  local err = self.session:ended()
  if err then
    if self.delivered then
      -- Enter went in (or, without submit, the whole paste): the text is delivered, and the
      -- waits after it only pace the next send, which reports the end. A text such as
      -- `/exit` ends the agent on purpose.
      self:finish(nil)
    else
      self:finish(err)
    end
    return
  end
  self[step](self, ...)
end

---Show the session if it is hidden or under another session's float, without moving the cursor, so the user sees what
---the agent is asking.
function Delivery:reveal()
  local session = self.session
  if session:is_in_view() then
    return
  end
  local win, err = session:show()
  if not win then
    require("duet.log").warn("session %s: cannot show the terminal: %s", session.id, err)
  end
end

---The input box in a read of the screen (see Session:read), or nil. A read that fails
---turns the waits off for this item: the send goes on as for an adapter that can't read
---the box. A box that is missing from a later read counts as not changed yet.
---@param state duet.ScreenState|nil
---@param read_err? string
---@return string|nil
function Delivery:box_of(state, read_err)
  if not self.reading then
    return nil
  elseif read_err then
    self.reading = false
    -- A session that is gone is reported by the next step.
    if self.session:is_running() then
      require("duet.log").warn("session %s: %s: not waiting for the input box", self.session.id, read_err)
    end
    return nil
  end
  return state and state.input
end

---The input box now, as Session:input reads it.
---@return string|nil
function Delivery:input()
  if not self.reading then
    return nil
  end
  local box, read_err = self.session:input()
  return self:box_of({ ready = true, input = box }, read_err)
end

---Step: fail with `err`.
---@param err string
function Delivery:fail(err)
  self:finish(err)
end

---Step: wait while the agent draws its screen again after a tab closed (see
---Session:repainting), at most `grace_ms`. Then one read: ready now, or the agent is starting
---up or asking something (a dialog): let the user see it, and wait. After `send.ready_timeout_ms` the send fails, or with
---`send.on_ready_timeout = "send"` goes on blind (see Delivery.blind): for an adapter that can
---no longer read its agent's screen (e.g. after an update of the agent). Only while the session
---has never read as ready: once it has, the adapter reads the screen, and an agent that is not
---ready is asking something (a permission dialog), which Enter would answer. An adapter without
---read_screen is not ready only during its start-up wait (see Session:read), which ends by
---`send.ready_timeout_ms` from the agent's start, before this wait's timeout (util.poll checks
---before it tests its deadline): the send goes on, never through send.on_ready_timeout. Nor is
---its terminal shown then: it is starting up, not asking something.
---A submitting send also waits, the same way, while the input box holds text (the user's draft,
---or a prompt the agent put back after an interrupt; duet.send.box.holds_text): the paste would
---be added to it and submitted with it. duet never clears it: after `send.ready_timeout_ms` the
---send fails. A ready screen with text in the box has read as ready, so this never goes on
---blind. A send without submit pastes after the text, as before.
function Delivery:ready()
  local session = self.session
  if session:repainting() and not self.waited_repaint then
    -- A tab closed: the agent is about to draw its screen again (#207), and a paste before
    -- that would be drawn for the old one. Wait for it, once, then read the screen.
    self.waited_repaint = true
    session:poll(self.timings.grace_ms, function()
      return not session:repainting()
    end, function(_, timed_out)
      if timed_out then
        require("duet.log").debug(
          "session %s: still repainting after %d ms: sending",
          session.id,
          self.timings.grace_ms
        )
      end
      self:go("ready")
    end, { later = true, name = "repaint" })
    return
  end
  -- A read of this loop turn (the status's screen check) is reused: one read per turn.
  local state, read_err = session:read_once()
  if not state then
    self:finish(read_err)
    return
  end
  -- Only logged: the send goes on as the screen says.
  local check_ok, check_err = pcall(function()
    require("duet.status").check_ready(session, state)
  end)
  if not check_ok then
    require("duet.log").error("session %s: status: %s", session.id, check_err)
  end
  local reads_input = require("duet.agents").reads_input(session.agent)
  -- A submitting send never goes into a box that holds the user's text: both would go out as
  -- one prompt. It waits, as for a dialog, for the user to clear or submit it.
  local empty_input = self.item.submit
  local holds_text = empty_input and reads_input and require("duet.send.box").holds_text(state.input)
  if state.ready and not holds_text then
    self:go("paste", state)
    return
  end
  if reads_input then
    self:reveal()
  end
  local timeout_ms = require("duet.config").get().send.ready_timeout_ms
  session:when_ready(timeout_ms, function(ready_err, timed_out, ready_state, reason)
    local blind = ready_err
      and timed_out
      and require("duet.config").get().send.on_ready_timeout == "send"
      and not select(2, session:state()).was_ready
    if blind then
      require("duet.log").warn(
        "session %s: never ready for input after %d ms (%s): sending anyway (send.on_ready_timeout)",
        session.id,
        timeout_ms,
        reason or "no reason given"
      )
      if not warned[session] then
        warned[session] = true
        local util = require("duet.util")
        util.notify(
          ("send: %s never read as ready%s: sending without waiting (send.on_ready_timeout)"):format(
            session.agent.name,
            reason and (" (" .. util.shorten(reason, util.REASON_CHARS) .. ")") or ""
          ),
          vim.log.levels.WARN
        )
      end
      self.blind = true
      self:go("paste", { ready = true })
      return
    elseif ready_err then
      self:go("fail", ready_err)
      return
    end
    self:go("paste", ready_state)
  end, { later = true, empty_input = empty_input })
end

---Get ready to paste, from the read that found the agent ready.
---@param ready_state duet.ScreenState the read that found it ready, in this loop turn
function Delivery:prepare(ready_state)
  local send = require("duet.send")
  local session = self.session
  self.writes = send.writes(self.item.text)
  require("duet.log").debug("session %s: sending %d bytes in %d writes", session.id, #self.item.text, #self.writes)
  -- With an adapter that reads the input box: what the box showed before the paste, to
  -- tell when the agent has taken the paste in, then Enter.
  self.reading = not self.blind and require("duet.agents").reads_input(session.agent)
  self.probe = send.probe(self.item.text)
  -- The read that found the agent ready shows the box as it is now: no need to read again.
  self.before = self:box_of(ready_state)
  -- An adapter that gives no box on the screen that found the agent ready doesn't read
  -- the box: don't wait for it. Later reads without a box count as not changed yet (a
  -- redraw can leave the box off screen for a moment).
  if self.reading and self.before == nil then
    self.reading = false
    require("duet.log").debug("session %s: no input box on the ready screen: not waiting for it", session.id)
  end
end

---Step: write the next part of the paste (the first call gets the read that found the agent
---ready), one write per loop turn. After the last one: submit after the submit delay, or
---done.
---@param ready_state? duet.ScreenState
function Delivery:paste(ready_state)
  if not self.writes then
    self:prepare(assert(ready_state, "send: the first paste step needs the ready read"))
  end
  self.next_write = self.next_write + 1
  local data = self.writes[self.next_write]
  if not data then
    if self.item.submit then
      vim.defer_fn(function()
        self:go("shown")
      end, require("duet.config").get().send.submit_delay_ms)
    else
      self:go("done")
    end
    return
  end
  local ok, err = self.session:write(data)
  if not ok then
    self:finish(err)
    return
  end
  if not self.item.submit and self.next_write == #self.writes then
    self.delivered = true
  end
  vim.schedule(function()
    self:go("paste")
  end)
end

---Step: wait until the agent shows the paste in its input: Enter before it has taken the
---paste in would be checked against an old screen. The agent may also have started asking
---something (a permission dialog) since the paste: Enter would answer it. Leave the text in
---its input instead, and drop the sends queued after it, which would be pasted after it and
---submitted with it.
function Delivery:shown()
  if self.blind then
    -- The screen never read as ready: a dialog can't be told from it either.
    self:go("enter")
    return
  end
  local box = require("duet.send.box")
  self.seen = false
  -- The last check's read, made in the loop turn the poll ends in: what Enter goes by.
  self.last = nil
  self.session:poll(self.timings.grace_ms, function()
    -- One read of the screen gives both whether the agent is ready and its input box.
    local state, check_err = self.session:read_once()
    self.last = state
    if not state then
      return nil, check_err
    elseif not state.ready then
      return false
    end
    local b = self:box_of(state)
    self.seen = self.reading and box.paste_shown(b, self.before, self.probe)
    return box.paste_check(state.ready, self.reading, b, self.before, self.probe)
  end, function(poll_err, timed_out)
    if poll_err then
      self:go("fail", poll_err)
      return
    end
    self:go("enter", timed_out)
  end)
end

---Step: press Enter, once the grace poll has ended (see Delivery:shown), then wait for the
---agent to take it in as M.after_enter says.
---@param timed_out? boolean the grace poll ran out of time
function Delivery:enter(timed_out)
  local session = self.session
  if timed_out then
    if not self.last.ready then
      self:reveal()
      -- The paste is in the input box only if the last read showed it there: a dialog can
      -- hide the box, or take the paste in itself.
      local box = require("duet.send.box")
      local pasted = self.reading and box.paste_shown(self.last.input, self.before, self.probe)
      self:finish(
        ("send: %s is asking something: the text was pasted but not submitted"):format(session.agent.name),
        pasted and { pasted = true } or nil
      )
      return
    end
    -- Ready, but the paste never showed: press Enter anyway, as for an agent
    -- whose input duet can't read.
    require("duet.log").debug("session %s: the paste did not show in the input", session.id)
  end
  self.box_at_enter = self:box_of(self.last)
  local ok, err = self.session:write(require("duet.send").SUBMIT)
  if not ok then
    self:finish(err)
    return
  end
  self.delivered = true
  -- A turn starts (duet.status), on a later turn: its listeners must neither fail the send nor
  -- run inside it.
  vim.schedule(function()
    local sent_ok, sent_err = pcall(function()
      require("duet.status").sent(session)
    end)
    if not sent_ok then
      require("duet.log").error("session %s: status: %s", session.id, sent_err)
    end
  end)
  local wait = require("duet.send.box").after_enter(self.reading, self.seen)
  if wait == "done" then
    self:go("done")
  elseif wait == "wait" then
    -- Drawn later, the paste would pass for Enter taken in: wait the whole time, unless
    -- the session ends first.
    self.session:poll(self.timings.settle_ms, function()
      return self.session:ended() ~= nil
    end, function()
      self:go("done")
    end, { later = true })
  else
    self:go("settle")
  end
end

---Step: wait until the agent has taken Enter in (see duet.send.box.enter_taken). Until then,
---a paste would land in the text being submitted (Claude Code submits a slash command after
---a moment, more so while it starts). A session that ends meanwhile turns the reading off,
---which ends the poll at once.
function Delivery:settle()
  local box = require("duet.send.box")
  local at = { before = self.before, shown = self.box_at_enter, probe = self.probe }
  -- From the next check on: the agent can't have drawn anything since `shown` was read.
  self.session:poll(self.timings.settle_ms, function()
    local b = self:input()
    if not self.reading then
      return true
    end
    return box.enter_taken(b, at)
  end, function(_, timed_out)
    if timed_out then
      require("duet.log").debug("session %s: the input did not change after Enter", self.session.id)
    end
    self:go("done")
  end, { later = true })
end

---Step: the item is delivered.
function Delivery:done()
  self:finish(nil)
end

M.Delivery = Delivery

---Deliver `item` to `session`: paste it once the agent is ready, and submit it if asked.
---Starts at once, in this loop turn. `on_end` is called once, with nil once the item is
---delivered, or with why it could not be (the session ended, a read or a write failed, the
---agent is asking something), and then `{ pasted = true }` when the whole text was pasted but
---not submitted (a dialog opened before Enter) and the input box, read with the dialog open,
---shows it.
---@param session duet.Session
---@param item duet.SendItem
---@param opts? duet.DeliveryOpts
---@param on_end fun(err?: string, info?: duet.SendInfo)
---@return duet.send.Delivery
function M.run(session, item, opts, on_end)
  local delivery = Delivery.new(session, item, opts, on_end)
  delivery:go("ready")
  return delivery
end

return M
