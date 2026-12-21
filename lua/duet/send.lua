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
-- The longest single-line text that duet looks for in the input box (see M.probe), in bytes.
-- opencode (1.19.6, 2.5.1) shows a one-line paste of more than 150 characters as a summary
-- (`[Pasted ~1 lines]`); 150 bytes are at most 150 characters, so a text the probe looks for
-- shows as it is. Above it, any change of the box counts.
M.PROBE_TEXT_MAX = 150

---@class duet.SendOpts
---@field submit? boolean press Enter after the paste (default: true)
---@field focus? boolean move the cursor into the agent's terminal (default: false)
---@field agent? string agent name (default: the current session's agent, else the `agent` option)
---@field session? duet.Session send to this session instead; it must be running
---@field on_done? fun(err?: string, info?: duet.SendInfo) called once the text is written, or with an
---  error if it could not be (see duet.SendInfo)
---@field timings? duet.SendTimings internal, for tests; not part of |duet.send()|

---@class duet.SendItem
---@field text string sanitized text
---@field submit boolean
---@field on_done? fun(err?: string, info?: duet.SendInfo)
---@field timings? duet.SendTimings internal, for tests (see duet.send.delivery)

---What `on_done` gets after the error, about how a send that failed ended.
---@class duet.SendInfo
---@field pasted? boolean the whole text is in the agent's input box but was not submitted: the
---  agent is asking something (a dialog opened before Enter), and its input box, read with the
---  dialog open, shows the text; Enter there submits it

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
---@type fun(text: string): string
M.compact = require("duet.send.box").compact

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

---Report how each item ended: through its `on_done`, or a notification for items without
---one (only once, however many failed together).
---@param items duet.SendItem[]
---@param err? string
---@param info? duet.SendInfo how the send of the first item failed (the others were never pasted)
local function finish(items, err, info)
  local notify = false
  for i, item in ipairs(items) do
    if item.on_done then
      local ok, cb_err = pcall(item.on_done, err, i == 1 and info or nil)
      if not ok then
        require("duet.log").error("send: on_done failed: %s", cb_err)
      end
    elseif err then
      notify = true
    end
  end
  if notify then
    ---@cast err string -- set: an item without on_done failed
    require("duet.util").notify(err, vim.log.levels.ERROR)
  end
end

---Write the session's queued items one after another (see duet.send.delivery), until its
---queue is empty.
---@param session duet.Session
local function process(session)
  local queue = queues[session.id]
  local item = queue and queue[1]
  if not item then
    queues[session.id] = nil
    return
  end
  require("duet.send.delivery").run(session, item, { timings = item.timings }, function(err, info)
    if err then
      -- Drop everything queued for the session: later text must not arrive without the
      -- text before it. Only the first one, the item being delivered, may have been pasted
      -- (`info`): the rest never were.
      queues[session.id] = nil
      require("duet.log").warn("session %s: %s", session.id, err)
      finish(queue, err, info)
      return
    end
    -- Finish the item and go on with the next one, on the next loop turn: this one may have
    -- read the screen already.
    table.remove(queue, 1)
    finish({ item })
    vim.schedule(function()
      process(session)
    end)
  end)
end

---Send text to the agent as one paste, and submit it. Returns once the text is queued;
---`opts.on_done` tells when it has been written. Starts the agent if it isn't running
---(showing its terminal, without moving the cursor). Each send waits until the agent's
---TUI is ready for input, so text never goes into a dialog; a hidden agent that is
---asking something is shown. If a dialog opens between the paste and Enter, the text is
---left pasted but not submitted, and the sends queued after it are dropped.
---Errors found at once are returned and `on_done` is not called. Later errors go to
---`on_done` (with `{ pasted = true }` after the error for a text left pasted but not
---submitted, see duet.SendInfo), or are shown to the user if there is none. `on_done` is always called after
---send() has returned. See |duet.send()|.
---@param text string
---@param opts? duet.SendOpts
---@return boolean|nil ok
---@return string|nil err
function M.send(text, opts)
  vim.validate("text", text, "string")
  vim.validate("opts", opts, "table", true)
  opts = opts or {}
  vim.validate("opts.timings", opts.timings, function(t)
    if t == nil then
      return true
    elseif type(t) ~= "table" then
      return false
    end
    for _, key in ipairs({ "grace_ms", "settle_ms" }) do
      local v = t[key]
      if v ~= nil and not (type(v) == "number" and v >= 0 and v < math.huge and v == math.floor(v)) then
        return false
      end
    end
    return true
  end, "table of non-negative integers (grace_ms, settle_ms)")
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
  local submit = opts.submit ~= false
  if submit then
    -- The adapter may change the text so its TUI takes Enter as submit (see duet.Agent).
    clean = M.sanitize(require("duet.agents").submit_text(session.agent, clean))
  end
  queue[#queue + 1] = { text = clean, submit = submit, on_done = opts.on_done, timings = vim.deepcopy(opts.timings) }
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

---Ask for a prompt with vim.ui.input (prefilled with `default`), expand its placeholders
---with `ctx` and send it, or only paste it without `submit`. Cancelling, or an empty
---input, sends nothing.
---@param default string
---@param ctx duet.Context
---@param submit boolean
local function ask_and_send(default, ctx, submit)
  vim.ui.input({ prompt = "duet> ", default = default }, function(input)
    if input == nil or vim.trim(input) == "" then
      return
    end
    local ok, err = expand_and_send(input, ctx, submit)
    if not ok then
      ---@cast err string
      require("duet.util").notify(err, vim.log.levels.ERROR)
    end
  end)
end

---`:[range]Duet[!] send [-i] [text]`: expand the placeholders in the text (see
---|duet-context|), send it and submit it, or only paste it with `!`. Without text, or
---with `-i` as the first word, ask for the text with vim.ui.input first (prefilled with
---the text after `-i`); the context is captured before the input opens.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil
---@return string|nil err
function M.cmd_send(args, opts)
  opts = opts or {}
  local text = opts.rest or table.concat(args, " ")
  -- The text to prefill the input with, or nil to send `text` as it is.
  local default ---@type string|nil
  if text:match("^%s*%-i%s*$") or vim.trim(text) == "" then
    default = ""
  else
    default = text:match("^%s*%-i%s+(.*)$")
  end
  local context = require("duet.context")
  -- Command options name no agent, so capture() can't fail.
  local ctx = assert(context.capture(opts))
  context.leave_visual()
  if default then
    ask_and_send(default, ctx, not opts.bang)
    return true
  end
  return expand_and_send(text, ctx, not opts.bang)
end

---The operator of `<Plug>(duet-send-op)`, run as 'operatorfunc' (|g@|): ask for a prompt
---prefilled with `{selection}`, which is the text of the motion, as `:Duet send -i
---{selection}` does for a selection. `.` repeats it on the text the motion gives there.
---@param kind string the kind of motion: "line", "char" or "block"
function M.operator(kind)
  local context = require("duet.context")
  -- No agent is named, so capture() can't fail.
  local ctx = assert(context.capture({}))
  -- From a code window only, as for a selection.
  if ctx.win == vim.api.nvim_get_current_win() and require("duet.util").is_code_window(ctx.win) then
    ctx.range = context.motion_range(ctx.buf, kind)
  end
  ask_and_send("{selection}", ctx, true)
end

return M
