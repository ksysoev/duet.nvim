---@brief The agent's question that waits for the user: one per agent session at a time (apart
--- from its review). M.ask() holds the session's slot and its status (`needs_you`, a mask over
--- the agent's own reports: duet.status.ask()) for the whole wait, then opens the question popup
--- (duet.ask.popup) at the next idle moment: once no key has been typed for IDLE_MS (since the
--- call or the last key), the editor waits for a command and no other question's popup is open
--- (M.can_open()). Opening leaves
--- Terminal, Insert and Replace mode; when it left one, or a key came within `review.key_guard_ms` before, the popup's
--- key guard ignores typed keys for `review.key_guard_ms`. The popup lies over the bottom rows of
--- the asking session's terminal window in the current tab, else in the middle of the editor.
--- The MCP tool `ask_user` (duet.tools.ask_user) calls this, and so does the hook `ask_user`
--- (duet.ask.hook), whose question may also be handed back to the agent's own dialog
--- (`on_hand_back`). M.focus() (`:Duet question`, M.cmd_focus()) puts the focus back in the
--- open popup. See |duet-ask-popup|.

local util = require("duet.util")

local M = {}

-- How long no key must be typed before the popup opens, in ms.
M.IDLE_MS = 500

-- How often the idle wait looks, in ms.
local IDLE_POLL_MS = 50

---@class duet.ask.AskOpts
---@field session_id string the asking agent session
---@field questions duet.ask.Question[]
---@field on_answer fun(answers: duet.ask.Answer[]|nil, err: string|nil) the answers, nil when dismissed (or with `err` when the popup could not open); not called after Handle:cancel()
---@field on_hand_back? fun() the user handed the question back to the agent's own dialog (the popup's `t`,
---  bound only with it); on_answer is not called then, nor this after Handle:cancel()

---A question that waits: Handle:cancel() ends it without an answer.
---@class duet.ask.Handle
---@field session_id string
---@field done boolean answered or cancelled
---@field popup? duet.ask.Popup once it opened
---@field package idle? duet.Poll the idle wait, until the popup opens
---@field package key_ns? integer the on_key namespace of the idle wait
---@field package release_status? fun() lowers the status mask
local Handle = {}
Handle.__index = Handle

-- The waiting question of each agent session, by session id.
---@type table<string, duet.ask.Handle>
local waiting = {}

---Whether a question of agent session `session_id` waits for the user.
---@param session_id string
---@return boolean
function M.busy(session_id)
  return waiting[session_id] ~= nil
end

---End the wait: the idle poll and key watch stop, the slot and the status are released.
---@param self duet.ask.Handle
local function release(self)
  self.done = true
  if self.idle then
    self.idle:cancel()
    self.idle = nil
  end
  if self.key_ns then
    vim.on_key(nil, self.key_ns)
    self.key_ns = nil
  end
  if waiting[self.session_id] == self then
    waiting[self.session_id] = nil
  end
  local lower = self.release_status
  if lower then
    self.release_status = nil
    lower()
  end
end

---The agent stopped waiting (it cancelled the call, or it timed out): the popup closes, or
---never opens; no answer. Idempotent.
function Handle:cancel()
  if self.done then
    return
  end
  if self.popup then
    self.popup:close()
  end
  release(self)
end

---The editor's state the idle check looks at.
---@class duet.ask.EditorState
---@field mode string nvim_get_mode().mode
---@field blocking boolean nvim_get_mode().blocking: a prompt waits for a key (getchar(), confirm())
---@field cmdwin boolean the command-line window is open
---@field filetype string the filetype of the current window's buffer
---@field popup_open? boolean another question's popup is open (focused or not)
---@field pum? boolean the completion menu is shown

---Whether the popup may open in `state` (pure): in Normal mode (also from a terminal), or in
---Insert, Replace or Terminal mode, which it leaves; not while a key is pending (an operator,
---`<C-o>` from Insert mode), while Insert mode completes (its menu shown, or the `ic`, `ix` sub-modes:
---:stopinsert does not end it), in Visual or Select mode, at the command line or a prompt
---(hit-enter, more, getchar(), confirm()), in the command-line window, or while another question
---popup is open (one popup on screen at a time) or has the focus.
---@param state duet.ask.EditorState
---@return boolean
function M.can_open(state)
  if state.blocking or state.cmdwin or state.popup_open or state.pum then
    return false
  end
  if state.filetype == "duet_ask" or state.filetype == "duet_ask_input" then
    return false
  end
  local mode = state.mode
  if mode == "n" or mode == "nt" or mode == "t" then
    return true
  end
  local first, last = mode:sub(1, 1), mode:sub(-1)
  -- `ic`, `ix`, `Rc`, `Rvx`, …: completion, which :stopinsert does not end.
  return (first == "i" or first == "R") and last ~= "c" and last ~= "x"
end

---Whether the popup of a question other than `self` is open.
---@param self duet.ask.Handle
---@return boolean
local function other_popup_open(self)
  for _, other in pairs(waiting) do
    if other ~= self and other.popup and not other.popup.closed then
      return true
    end
  end
  return false
end

---The editor's state now, for M.can_open() of `self`.
---@param self duet.ask.Handle
---@return duet.ask.EditorState
local function editor_state(self)
  local mode = vim.api.nvim_get_mode()
  return {
    mode = mode.mode,
    blocking = mode.blocking,
    cmdwin = vim.fn.getcmdwintype() ~= "",
    filetype = vim.bo[vim.api.nvim_get_current_buf()].filetype,
    popup_open = other_popup_open(self),
    pum = vim.fn.pumvisible() == 1,
  }
end

---Leave Terminal, Insert and Replace mode, so the popup opens in Normal mode.
---@return boolean left the user was in one of them
local function stop_insert()
  local first = vim.api.nvim_get_mode().mode:sub(1, 1)
  if first == "t" or first == "i" or first == "R" then
    vim.cmd.stopinsert()
    return true
  end
  return false
end

---Where the popup of session `session_id` goes: its terminal window in the current tab, else
---the editor.
---@param session_id string
---@return duet.ask.Anchor
local function anchor_of(session_id)
  local session = require("duet.terminal").get(session_id)
  local win = session and session:window()
  if win then
    return { win = win, width = vim.api.nvim_win_get_width(win), height = vim.api.nvim_win_get_height(win) }
  end
  return { columns = vim.o.columns, lines = math.max(1, vim.o.lines - vim.o.cmdheight) }
end

---Open the popup of `self` now.
---@param self duet.ask.Handle
---@param opts duet.ask.AskOpts
---@param last_key? number when the last key was typed (vim.uv.hrtime()), since the call
local function open(self, opts, last_key)
  local guard_ms = require("duet.config").get().review.key_guard_ms
  local typing = stop_insert()
  local recent = last_key ~= nil and (vim.uv.hrtime() - last_key) / 1e6 < guard_ms
  local popup, err = require("duet.ask.popup").Popup.new({
    questions = opts.questions,
    guard_ms = (typing or recent) and guard_ms or 0,
    anchor = function()
      return anchor_of(self.session_id)
    end,
    on_done = function(answers)
      release(self)
      opts.on_answer(answers)
    end,
    on_hand_back = opts.on_hand_back and function()
      release(self)
      opts.on_hand_back()
    end or nil,
  })
  if not popup then
    require("duet.log").error("%s", err)
    release(self)
    opts.on_answer(nil, err)
    return
  end
  self.popup = popup
end

---Ask the user `opts.questions` for agent session `opts.session_id`: the popup opens at the next
---idle moment, and `opts.on_answer` gets the answers once the user is done (see the module's
---description). Nil and an error when a question of the session already waits.
---@param opts duet.ask.AskOpts
---@return duet.ask.Handle|nil handle
---@return string|nil err
function M.ask(opts)
  if M.busy(opts.session_id) then
    return nil, "ask: a question already waits for the user in this session"
  end
  local self = setmetatable({ session_id = opts.session_id, done = false }, Handle) ---@type duet.ask.Handle
  waiting[opts.session_id] = self
  local session = require("duet.terminal").get(opts.session_id)
  if session then
    self.release_status = require("duet.status").ask(session)
  end
  local started = vim.uv.hrtime()
  local last_key ---@type number|nil
  self.key_ns = vim.on_key(function(_, typed)
    if typed ~= nil and typed ~= "" then
      last_key = vim.uv.hrtime()
    end
  end)
  self.idle = util.poll(nil, function()
    if self.done then
      return true
    end
    local quiet_since = last_key or started
    if (vim.uv.hrtime() - quiet_since) / 1e6 < M.IDLE_MS then
      return false
    end
    return M.can_open(editor_state(self))
  end, function(poll_err)
    self.idle = nil
    if self.done then
      return
    end
    if self.key_ns then
      vim.on_key(nil, self.key_ns)
      self.key_ns = nil
    end
    if poll_err then
      release(self)
      opts.on_answer(nil, "ask: " .. poll_err)
      return
    end
    local ok, err = pcall(open, self, opts, last_key)
    if not ok and not self.done then
      local line = util.error_line("ask: cannot open the question", err)
      if self.popup then
        self.popup:close()
      end
      release(self)
      opts.on_answer(nil, line)
    end
  end, { later = true, interval_ms = IDLE_POLL_MS, name = "ask: idle" })
  return self
end

---Put the focus back in the question popup that is open (one at a time: M.can_open()), on its
---question and choice (duet.ask.Popup:focus()). Nil and why not when no popup is open: a
---question waits for the next idle moment to open it, or none waits.
---@return boolean|nil focused
---@return string|nil reason
function M.focus()
  local pending = false
  for _, handle in pairs(waiting) do
    local popup = handle.popup
    if popup and not popup.closed then
      if popup:focus() then
        return true
      end
    elseif not handle.done then
      pending = true
    end
  end
  if pending then
    return nil, "ask: the question opens at the next idle moment"
  end
  return nil, "ask: no question waits for your answer"
end

---`:Duet question`: put the focus back in the question popup (M.focus()); without one, a
---message says why (not an error).
---@param args string[]
---@return boolean|nil ok
---@return string|nil err
function M.cmd_focus(args)
  if args[1] ~= nil then
    return nil, "question: takes no arguments"
  end
  local ok, reason = M.focus()
  if not ok then
    util.notify(reason or "ask: no question waits for your answer")
  end
  return true
end

return M
