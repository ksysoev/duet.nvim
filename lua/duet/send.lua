---@brief Send text to the agent: type it into the agent's terminal.
--- Agent TUIs take a newline as "submit", so text goes in as one bracketed paste
--- (`ESC [200~` … `ESC [201~`) and is submitted with a carriage return after a short delay,
--- once the TUI has taken the paste in. Control characters are removed first, so text can't
--- end the paste early or type keys. Large payloads are written in chunks, one per event
--- loop turn, so the editor stays responsive. Sends to one session run in order. Each
--- send waits until the agent's TUI is ready for input (its input prompt is on screen, not
--- a dialog); if the agent isn't running it is started first.
--- See |duet-send|.

local M = {}

M.PASTE_START = "\27[200~"
M.PASTE_END = "\27[201~"
M.SUBMIT = "\r"
-- Bytes per nvim_chan_send call.
M.CHUNK_SIZE = 4096
-- How long the agent may look not ready when Enter is due before duet takes it for a
-- dialog: a redraw, e.g. after a large paste, can leave the input box off screen for a
-- while. A real dialog only makes the send fail later.
-- It is also how long the agent may take to show the paste in its input box (with an
-- adapter that reads the input box) before duet presses Enter anyway.
M.SUBMIT_GRACE_MS = 2000
-- With an adapter that reads the input box: how long the agent may take to show that it took
-- Enter in (its input box changes) before the next send goes on anyway.
M.SUBMIT_SETTLE_MS = 2000
-- The longest single-line text that duet looks for in the input box (see M.probe).
M.PROBE_TEXT_MAX = 200

---@class duet.SendOpts
---@field submit? boolean press Enter after the paste (default: true)
---@field focus? boolean move the cursor into the agent's terminal (default: false)
---@field agent? string agent name (default: the current session's agent, else the `agent` option)
---@field session? duet.Session send to this session instead; it must be running
---@field on_done? fun(err?: string) called once the text is written, or with an error if it could not be

---@class duet.SendItem
---@field text string sanitized text
---@field submit boolean
---@field on_done? fun(err?: string)

---Pending sends per session id, written one at a time.
---@type table<string, duet.SendItem[]>
local queues = {}

---Remove characters that could break the TUI or end the paste early: every C0 control
---character except newline and tab, DEL, and the C1 controls (U+0080 to U+009F). Line
---endings become "\n". Pure.
---@param text string
---@return string
function M.sanitize(text)
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  text = text:gsub("[%z\1-\8\11\12\14-\31\127]", "")
  -- C1 controls as UTF-8. Bytes 0x80 to 0x9F on their own are continuation bytes of other
  -- characters, so they stay.
  return (text:gsub("\194[\128-\159]", ""))
end

---Wrap text in bracketed paste markers. Pure.
---@param text string sanitized text
---@return string
function M.payload(text)
  return M.PASTE_START .. text .. M.PASTE_END
end

---Split `data` into chunks of at most `size` bytes, never inside a UTF-8 character (unless
---a single character is longer than `size`, or the data is not UTF-8). Pure.
---@param data string
---@param size integer chunk size in bytes, at least 1
---@return string[]
function M.chunks(data, size)
  vim.validate("size", size, function(v)
    return type(v) == "number" and v >= 1
  end, "positive number")
  local list = {}
  local i, n = 1, #data
  while i <= n do
    local j = math.min(i + size - 1, n)
    if j < n then
      -- Step back from the next byte to the start of its character.
      local k = j + 1
      while k > i and data:byte(k) >= 0x80 and data:byte(k) < 0xC0 do
        k = k - 1
      end
      if k > i then
        j = k - 1
      end
    end
    list[#list + 1] = data:sub(i, j)
    i = j + 1
  end
  return list
end

---The writes for one paste. A paste that fits in a chunk is one write, so nothing the
---user types can land inside it. A longer one is the start marker, the text in chunks,
---then the end marker: the markers go on their own, so a chunk boundary never splits one
---(an agent could read the ESC of a split marker as the Escape key). Pure.
---@param text string sanitized text
---@return string[]
function M.writes(text)
  local whole = M.payload(text)
  if #whole <= M.CHUNK_SIZE then
    return { whole }
  end
  local list = { M.PASTE_START }
  vim.list_extend(list, M.chunks(text, M.CHUNK_SIZE))
  list[#list + 1] = M.PASTE_END
  return list
end

---Remove whitespace, no-break spaces included: an agent's input box may wrap a text,
---indent its rows, or put a no-break space after a mode character (Claude Code shows `!ls`
---as `!` and U+00A0 then `ls`). Pure.
---@param text string
---@return string
function M.compact(text)
  return (text:gsub("%s", ""):gsub("\194\160", ""))
end

---What the agent's input box ends with, compacted (see M.compact), while `text` is in it:
---the whole text. nil for text with several lines or more than PROBE_TEXT_MAX bytes, which
---an agent may show as a summary such as `[Pasted text #1 +20 lines]`, or text that is
---only whitespace once compacted. Pure.
---@param text string sanitized text
---@return string|nil
function M.probe(text)
  if text:find("\n") or #text > M.PROBE_TEXT_MAX then
    return nil
  end
  local probe = M.compact(text)
  return probe ~= "" and probe or nil
end

---Whether the input box `box` shows the text whose probe is `probe` (see M.probe): pasted
---text goes at the end of the box, so a placeholder that only holds the same words, such
---as Claude Code's `Try "write a test…"`, doesn't count.
---@param box string
---@param probe string
---@return boolean
local function shows(box, probe)
  return vim.endswith(M.compact(box), probe)
end

---@param session duet.Session
---@param data string
---@return boolean|nil ok
---@return string|nil err
local function write(session, data)
  if not session:is_running() then
    -- Stopped by duet (stop, restart) while it ran, though its job may still be ending.
    local _, detail = session:state()
    local how = detail.stopped and "was stopped" or "exited"
    return nil, ("send: %s %s"):format(session.agent.name, how)
  end
  local ok, err = pcall(vim.api.nvim_chan_send, session.job, data)
  if not ok then
    return nil, ("send: cannot write to %s: %s"):format(session.agent.name, err)
  end
  return true
end

---Report how each item ended: through its `on_done`, or a notification for items without
---one (only once, however many failed together).
---@param items duet.SendItem[]
---@param err? string
local function finish(items, err)
  local notify = false
  for _, item in ipairs(items) do
    if item.on_done then
      local ok, cb_err = pcall(item.on_done, err)
      if not ok then
        require("duet.log").error("send: on_done failed: %s", cb_err)
      end
    elseif err then
      notify = true
    end
  end
  if notify then
    require("duet.util").notify(err, vim.log.levels.ERROR)
  end
end

---Show the session if it is hidden, without moving the cursor, so the user sees what
---the agent is asking.
---@param session duet.Session
local function reveal(session)
  if session:is_visible() then
    return
  end
  local win, err = session:show()
  if not win then
    require("duet.log").warn("session %s: cannot show the terminal: %s", session.id, err)
  end
end

---Write the session's queued items one after another, until its queue is empty.
---@param session duet.Session
local function process(session)
  local queue = queues[session.id]
  local item = queue and queue[1]
  if not item then
    queues[session.id] = nil
    return
  end

  ---Finish the item and go on with the next one, on the next loop turn: this one may have
  ---read the screen already.
  local function done()
    table.remove(queue, 1)
    finish({ item })
    vim.schedule(function()
      process(session)
    end)
  end

  -- Drop everything queued for the session: later text must not arrive without the
  -- text before it.
  local function fail(err)
    queues[session.id] = nil
    require("duet.log").warn("session %s: %s", session.id, err)
    finish(queue, err)
  end

  ---Write the item, once the agent is ready for input.
  ---@param ready_state duet.ScreenState the read that found it ready, in this loop turn
  local function deliver(ready_state)
    local writes = M.writes(item.text)
    require("duet.log").debug("session %s: sending %d bytes in %d writes", session.id, #item.text, #writes)
    -- With an adapter that reads the input box: what the box showed before the paste, to
    -- tell when the agent has taken the paste in, then Enter.
    local reading = require("duet.agents").reads_input(session.agent)
    local probe = M.probe(item.text)
    ---The input box in a read of the screen (see Session:read), or nil. A read that fails
    ---turns the waits off for this item: the send goes on as for an adapter that can't read
    ---the box. A box that is missing from a later read counts as not changed yet.
    ---@param state duet.ScreenState|nil
    ---@param read_err? string
    ---@return string|nil
    local function box_of(state, read_err)
      local input_err = state and state.input_err or read_err
      if not reading then
        return nil
      elseif input_err then
        reading = false
        -- A session that is gone is reported by the write, or by the next item.
        if session:is_running() then
          require("duet.log").warn("session %s: %s: not waiting for the input box", session.id, input_err)
        end
        return nil
      end
      return state and state.input
    end
    ---The input box now, as Session:input reads it: with a deprecated `read_input`, only it
    ---runs, so a failing `is_ready` doesn't stop the waits on the box.
    local function input()
      if not reading then
        return nil
      end
      local box, input_err = session:input()
      return box_of({ ready = true, input = box }, input_err)
    end
    ---Whether `box` shows the text: it has changed since `from`, and holds the text when
    ---it has a probe.
    local function holds(box, from)
      return box ~= nil and box ~= from and (not probe or shows(box, probe))
    end
    -- The read that found the agent ready shows the box as it is now: no need to read again.
    local before = box_of(ready_state)
    -- A `read_screen` adapter that gives no box on the screen that found the agent ready
    -- doesn't read the box: don't wait for it. A deprecated `read_input` that finds no box
    -- keeps the waits on, as it always did. Later reads without a box count as not changed
    -- yet (a redraw can leave the box off screen for a moment).
    if reading and before == nil and session.agent.read_screen then
      reading = false
      require("duet.log").debug("session %s: no input box on the ready screen: not waiting for it", session.id)
    end
    local i = 0
    ---@param seen boolean the paste showed in the box
    ---@param state duet.ScreenState the grace poll's last read, in this loop turn
    local function press_enter(seen, state)
      local shown = box_of(state)
      local ok, err = write(session, M.SUBMIT)
      if not ok then
        fail(err)
        return
      end
      if not reading then
        done()
        return
      elseif not seen then
        -- Drawn later, the paste would pass for Enter taken in: wait the whole time.
        vim.defer_fn(done, M.SUBMIT_SETTLE_MS)
        return
      end
      -- Wait until the agent has taken Enter in: the box has changed, and is back to what
      -- it showed before the paste, or no longer shows the text (without a probe: holds
      -- less than at Enter, so a summary drawn late doesn't count). Until then, a paste
      -- would land in the text being submitted (Claude Code submits a slash command after
      -- a moment, more so while it starts).
      local shown_size = #M.compact(shown or "")
      -- From the next check on: the agent can't have drawn anything since `shown` was read.
      session:poll(M.SUBMIT_SETTLE_MS, function()
        local box = input()
        if not reading then
          return true
        elseif box == nil or box == shown then
          return false
        elseif box == before then
          return true
        elseif probe then
          return not shows(box, probe)
        end
        return #M.compact(box) < shown_size
      end, function(_, timed_out)
        if timed_out then
          require("duet.log").debug("session %s: the input did not change after Enter", session.id)
        end
        done()
      end, { later = true })
    end
    local function submit()
      -- Wait until the agent shows the paste in its input: Enter before it has taken the
      -- paste in would be checked against an old screen. The agent may also have started
      -- asking something (a permission dialog) since the paste: Enter would answer it.
      -- Leave the text in its input instead, and drop the sends queued after it, which
      -- would be pasted after it and submitted with it.
      local seen = false
      -- The last check's read, made in the loop turn the poll ends in: what Enter goes by.
      local last
      session:poll(M.SUBMIT_GRACE_MS, function()
        -- One read of the screen gives both whether the agent is ready and its input box.
        local state, check_err = session:read()
        last = state
        if not state then
          return nil, check_err
        elseif not state.ready then
          return false
        end
        local box = box_of(state)
        seen = reading and holds(box, before)
        return seen or not reading
      end, function(poll_err, timed_out)
        if poll_err then
          fail(poll_err)
          return
        elseif timed_out then
          if not last.ready then
            reveal(session)
            fail(("send: %s is asking something: the text was pasted but not submitted"):format(session.agent.name))
            return
          end
          -- Ready, but the paste never showed: press Enter anyway, as for an agent
          -- whose input duet can't read.
          require("duet.log").debug("session %s: the paste did not show in the input", session.id)
        end
        press_enter(seen, last)
      end)
    end
    local function write_next()
      i = i + 1
      if i > #writes then
        if item.submit then
          vim.defer_fn(submit, require("duet.config").get().send.submit_delay_ms)
        else
          done()
        end
        return
      end
      local ok, err = write(session, writes[i])
      if not ok then
        fail(err)
        return
      end
      vim.schedule(write_next)
    end
    write_next()
  end

  -- One read: ready now, or the agent is starting up or asking something (a dialog): let
  -- the user see it, and wait.
  local state, read_err = session:read()
  if not state then
    fail(read_err)
    return
  elseif state.ready then
    deliver(state)
    return
  end
  reveal(session)
  session:when_ready(require("duet.config").get().send.ready_timeout_ms, function(ready_err, _, ready_state)
    if ready_err then
      fail(ready_err)
      return
    end
    deliver(ready_state)
  end, { later = true })
end

---Send text to the agent as one paste, and submit it. Returns once the text is queued;
---`opts.on_done` tells when it has been written. Starts the agent if it isn't running
---(showing its terminal, without moving the cursor). Each send waits until the agent's
---TUI is ready for input, so text never goes into a dialog; a hidden agent that is
---asking something is shown. If a dialog opens between the paste and Enter, the text is
---left pasted but not submitted, and the sends queued after it are dropped.
---Errors found at once are returned and `on_done` is not called. Later errors go to
---`on_done`, or are shown to the user if there is none. `on_done` is always called after
---send() has returned. See |duet.send()|.
---@param text string
---@param opts? duet.SendOpts
---@return boolean|nil ok
---@return string|nil err
function M.send(text, opts)
  vim.validate("text", text, "string")
  vim.validate("opts", opts, "table", true)
  opts = opts or {}
  local clean = M.sanitize(text)
  if vim.trim(clean) == "" then
    return nil, "send: nothing to send"
  end

  local session, err = opts.session, nil
  if session then
    if not session:is_running() then
      return nil, ("send: %s is not running"):format(session.agent.name)
    end
  else
    session, err = require("duet.terminal").ensure(opts.agent, { show = true })
    if not session then
      return nil, err
    end
  end
  if opts.focus then
    local win, focus_err = session:focus()
    if not win then
      return nil, focus_err
    end
  end

  local queue = queues[session.id]
  local idle = queue == nil
  if idle then
    queue = {}
    queues[session.id] = queue
  end
  queue[#queue + 1] = { text = clean, submit = opts.submit ~= false, on_done = opts.on_done }
  if idle then
    -- On the next loop turn, so on_done never runs before send() returns.
    vim.schedule(function()
      process(session)
    end)
  end
  return true
end

-- Command handlers ------------------------------------------------------------

---Expand `{name}` placeholders in `text` with `ctx`, then send it.
---@param text string
---@param ctx duet.Context
---@param submit boolean
---@return boolean|nil
---@return string|nil err
local function expand_and_send(text, ctx, submit)
  local expanded, err, warning = require("duet.context").expand(text, ctx)
  if not expanded then
    return nil, "send: " .. err
  end
  if warning then
    require("duet.util").notify("send: " .. warning, vim.log.levels.WARN)
  end
  return M.send(expanded, { submit = submit })
end

---`:[range]Duet[!] send <text>`: expand the placeholders in the text (see
---|duet-context|), send it and submit it, or only paste it with `!`.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil
---@return string|nil err
function M.cmd_send(args, opts)
  opts = opts or {}
  local text = opts.rest or table.concat(args, " ")
  if vim.trim(text) == "" then
    return nil, "send: usage: :Duet send <text>"
  end
  local context = require("duet.context")
  -- Command options name no agent, so capture() can't fail.
  local ctx = assert(context.capture(opts))
  context.leave_visual()
  return expand_and_send(text, ctx, not opts.bang)
end

---`:[range]Duet[!] prompt [text]`: ask for text with vim.ui.input (prefilled with
---`text`), expand its placeholders and send it, or only paste it with `!`. The context
---is captured before the input opens. Cancelling sends nothing.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean
function M.cmd_prompt(args, opts)
  opts = opts or {}
  local default = opts.rest or table.concat(args, " ")
  local context = require("duet.context")
  -- Command options name no agent, so capture() can't fail.
  local ctx = assert(context.capture(opts))
  context.leave_visual()
  vim.ui.input({ prompt = "duet> ", default = default }, function(input)
    if input == nil or vim.trim(input) == "" then
      return
    end
    local ok, err = expand_and_send(input, ctx, not opts.bang)
    if not ok then
      require("duet.util").notify(err, vim.log.levels.ERROR)
    end
  end)
  return true
end

return M
