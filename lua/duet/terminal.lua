---@brief Agent terminal sessions: spawn the agent CLI in a Neovim terminal, show and hide it.
--- A project has one session per (agent, project root): the one the commands, a send and a review
--- act on. The project root is the git root of the current directory, or the directory itself
--- outside a repository. Beside it there can be side sessions (M.start_side()), each held by the
--- feature that started it (Session.side): M.find(), M.current() and M.target() never give one, its
--- terminal is a float whatever `terminal.layout` is, and it is not restarted. Each session has a run
--- dir, `stdpath("run")/duet/<id>/`, that holds the files the adapter asked for; `duet.launch`
--- prepares the plan and writes them, the session spawns it. The run dir is removed when the
--- job exits. See |duet-terminal|.
--- Other modules read a session's lifecycle through Session:state() and Session:is_running(),
--- write to the agent through Session:write(), and hide and show a terminal window through
--- Session:hide_restorable(): none sets a terminal window's config or layout. They may read
--- duet.terminal.layout's sizes (layout.axis(), layout.editor_size()), and duet.open.txn's
--- rollback puts a terminal split's width or height back after a failed open.

local M = {}

local exit = require("duet.terminal.exit")
local layout = require("duet.terminal.layout")
local lifecycle = require("duet.terminal.lifecycle")
local windows = require("duet.terminal.windows")

---@class duet.Session
---@field id string session id, also the name of its run dir
---@field agent duet.Agent adapter instance the session was started with
---@field root string project root, the agent's working directory
---@field side string|nil what a side session belongs to (e.g. "a review"; see M.start_side()); nil for the
---  project's session
---@field run_dir string absolute path of the per-session directory
---@field argv string[] the command line the agent was started with (see |:Duet-info|)
---@field files string[] paths of the files written into the run dir for the agent
---@field skills string[] names of the skills the agent was given when it started (`spec.skills`), in order;
---  empty when the plan has `skills_off` (the agent takes none)
---@field hooks string[] names of the duet hooks the agent was given when it started (`spec.hooks`), each
---  once, in order
---@field conversation_id string|nil the agent's conversation id, from its last payload of the hook
---  `status` that had one (duet.status; the adapter's read_conversation)
---@field conversation_empty boolean|nil that conversation has had no turn yet, as far as the payload says
---@field resumed string|nil the conversation the session was started to resume (`spec.resume`; see
---  Session:restart()), which a restart resumes again until a hook reports the agent's own
---@field forked_from string|nil the id of the conversation a side session started with a copy of; nil when
---  it started fresh, also when the adapter declined the fork (its plan's `fork_off`)
---@field buf integer terminal buffer
---@field job integer|nil job id while the agent runs
---@field exit_code integer|nil exit code once the job has exited
---@field exit_seen boolean the terminal has been shown since the job exited
---@field last_used integer order of last use, higher is more recent
---@field released boolean duet let go of the session (stop, restart, wiping the buffer, a failed start), so
---  its exit is expected
---@field stopped boolean duet stopped the agent while it ran (stop, restart, wiping the buffer)
---@field seen_ready boolean the agent's TUI has been ready for input at least once
---@field started_at integer|nil the loop time (vim.uv.now()) its job started, for the start-up wait of an
---  adapter without read_screen (see Session:read)
---@field out_tick integer|nil the terminal buffer's changedtick when the start-up wait last saw it change
---@field out_text string|nil the terminal buffer's text (its lines joined) the start-up wait last saw
---@field out_at integer|nil the loop time the start-up wait last saw new text (or the job started)
---@field drawn boolean|nil the agent has drawn some text since its job started, counting text already there
---  when jobstart() returned (the start-up wait)
---@field quiet_logged boolean|nil the start-up wait has logged that it reached its cap
---@field exec_guard duet.ExecGuard the guard of the agent's process until it has run exec (see
---  duet.terminal.exec_guard): its pending state and the hidden start float
---@field rows integer|nil height last read from its pty, or of the tallest window last seen showing it, or of
---  its hidden start float
---@field last_screen { rows: integer, lines: integer }|nil size of the last screen read, for the log
---@field read_at integer|nil the loop time (vim.uv.now()) of the last read of the screen
---@field read_state duet.ScreenState|nil what the last read of the screen gave (nil when it failed), for
---  Session:read_once(); dropped by Session:write() (a later turn in the same millisecond of
---  vim.uv.now() reuses it only while the terminal's changedtick is read_tick: no callback is
---  scheduled per read, which a vim.wait() whose condition reads the screen would run without end)
---@field read_tick integer|nil the terminal buffer's changedtick at the last read of the screen
---@field insert_pending boolean|nil duet asked for Terminal mode in the terminal (`:startinsert`), and it
---  has not landed yet (see start_insert())
local Session = {}
Session.__index = Session
M.Session = Session

---@type table<string, duet.Session>
local sessions = {}
local id_counter = 0
local use_counter = 0
---@type integer|nil
local augroup

local FILETYPE = "duet_terminal"
-- How often Session:poll checks (readiness, the input box). Each check that reads the screen
-- takes one snapshot of it (see Session:read and duet.terminal.screen): the screen's rows
-- when its height is known, never the scrollback above them, else the last lines down to the
-- last non-blank one.
local READY_POLL_MS = 50
-- The start-up wait of an adapter without read_screen (see Session:read): until it is first
-- seen ready, the agent is ready once its terminal has drawn some output and then shown
-- nothing new for this long.
local START_QUIET_MS = 300
-- Each session's pending polls (see Session:poll), ended on release. A poll leaves when it
-- calls back; one its caller cancelled, when the session starts its next poll. Kept off the
-- session, so a session stays plain data (e.g. for terminal.list() over RPC).
---@type table<duet.Session, table<duet.Poll, true>>
local pending_polls = {}

local function config()
  return require("duet.config").get().terminal
end

local function next_use()
  use_counter = use_counter + 1
  return use_counter
end

---The names of the duet hooks in `hooks` (a launch spec's), each once, in order.
---@param hooks duet.HookSpec[]|nil
---@return string[]
local function hook_names(hooks)
  local names = {}
  for _, hook in ipairs(hooks or {}) do
    if not vim.list_contains(names, hook.name) then
      names[#names + 1] = hook.name
    end
  end
  return names
end

local function new_id()
  id_counter = id_counter + 1
  return ("%d-%d-%d"):format(vim.uv.os_getpid(), os.time(), id_counter)
end

---Project root for a directory: its git root, or the directory itself.
---@param cwd? string default: the current window's working directory
---@return string
function M.root(cwd)
  cwd = cwd or vim.fn.getcwd()
  return require("duet.util").git_root(cwd) or vim.fs.normalize(vim.fs.abspath(cwd), { expand_env = false })
end

-- The agent's exit lives in duet.terminal.exit. Its pure functions stay available here.
M.exit_reason = exit.exit_reason
M.tail = exit.tail
M.exit_message = exit.exit_message
M.exit_hint = exit.exit_hint

---The title of the session's float.
---@param self duet.Session
---@return string
local function title(self)
  return (" %s "):format(self:label())
end

---The layout the session's terminal opens in: a side session's is a float; nil is
---`terminal.layout`.
---@param self duet.Session
---@return "float"|nil
local function layout_for(self)
  return self.side and "float" or nil
end

-- Sessions ------------------------------------------------------------------

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.terminal", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    desc = "duet: stop agent sessions",
    callback = function()
      M.stop_all()
    end,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    desc = "duet: make the agents redraw after a tab closes",
    callback = function()
      -- When the tabline goes away, Neovim lays the remaining tab out with it for a moment,
      -- which leaves an alt-screen agent drawing one row off (#207): see duet.terminal.repaint.
      require("duet.terminal.repaint").tab_closed(M.list())
    end,
  })
  layout.autocmds(augroup)
  require("duet.util").track_code_windows(augroup)
end

---End the session's pending polls (see Session:poll): their timers close now, and their
---callbacks get, on the next turn, why the agent no longer runs.
---@param self duet.Session
local function end_polls(self)
  local polls = pending_polls[self] or {}
  pending_polls[self] = nil
  for poll in pairs(polls) do
    poll:fail(self:ended() or ("terminal: %s was stopped"):format(self.agent.name))
  end
end

---Tell duet.status that the session's lifecycle changed (ready for the first time, exited,
---released). Under pcall: the status never breaks the terminal.
---@param self duet.Session
local function status_changed(self)
  local ok, err = pcall(function()
    require("duet.status").lifecycle(self)
  end)
  if not ok then
    require("duet.log").error("session %s: status: %s", self.id, err)
  end
end

---Let go of the session: stop its job, forget it and clean up now. Safe to call more than once.
---@param self duet.Session
local function release(self)
  local running = self:is_running()
  self.released = true
  self.exec_guard:release()
  sessions[self.id] = nil
  if running then
    self.stopped = true
    self.exec_guard:stop(self.job)
  end
  end_polls(self)
  require("duet.launch").remove(self.run_dir)
  require("duet.watch").refresh()
  status_changed(self)
end

---Close every window that shows the session's buffer (see duet.terminal.windows), and the
---hidden start float.
---@param self duet.Session
local function close_windows(self)
  self.exec_guard:close_float()
  for _, failed in ipairs(windows.close_windows(self.buf)) do
    require("duet.log").warn("session %s: cannot close window %d: %s", self.id, failed.win, failed.err)
  end
end

---Close an exited session's terminal: its windows, then its buffer. BufUnload releases
---the session.
---@param self duet.Session
---@return boolean ok false if the buffer could not be wiped (e.g. E11)
local function close_exited(self)
  close_windows(self)
  local ok, err = windows.wipe_now(self.buf)
  if not ok then
    require("duet.log").warn("session %s: cannot close the terminal: %s", self.id, err)
  end
  return ok
end

---Record the job's exit and remove the run dir. An exit duet did not ask for is handled by
---duet.terminal.exit: the terminal is closed or kept, and an error exit reported.
---@param self duet.Session
---@param code integer
local function on_exit(self, code)
  self.job = nil
  self.exit_code = code
  require("duet.launch").remove(self.run_dir)
  require("duet.watch").refresh()
  status_changed(self)
  if self:state() == "released" then
    return
  end
  -- spawn() runs ensure_autocmds() before the job starts, so the group exists by its exit.
  exit.handle(self, code, {
    group = augroup --[[@as integer]],
    close = close_exited,
  })
end

---Enter Terminal mode in the session's terminal, the current buffer. `:startinsert` takes
---effect only once the command that asked for it ends, in whichever window is current then:
---a wipe or hide of the terminal in the same command would leave the editor in Insert mode
---in another buffer (#168). So the request is remembered, and taken back if the terminal is
---left before it lands (see setup_buffer()). Not when Insert or Terminal mode is already on:
---then the mode is the user's, not duet's to take back, and no TermEnter would clear it.
---@param self duet.Session
local function start_insert(self)
  local mode = vim.api.nvim_get_mode().mode
  if not (mode:match("^[iRt]") or mode:match("^ni")) then
    self.insert_pending = true
  end
  vim.cmd.startinsert()
end

---Map `terminal.keys` in the terminal (see duet.terminal.keys).
---@param self duet.Session
local function set_keymaps(self)
  local clicks = require("duet.terminal.keys").map(self)
  -- In Normal mode in any window too, so a click on a link opens it from a code window;
  -- also with none, to stop mapping the keys no longer bound.
  require("duet.links.mouse").map_global(clicks)
end

---Follow file links in the terminal: OSC 8 hyperlinks always, and underlining with
---`links.highlight`, read when the terminal starts. Highlight the placeholders typed in it
---(`placeholders.enabled` is read at each pass).
---@param self duet.Session
local function attach_links(self)
  local links = require("duet.links")
  links.attach_osc8(self.buf)
  if require("duet.config").get().links.highlight then
    links.attach_highlighter(self.buf)
  end
  require("duet.context.highlight").attach(self.buf)
end

---@param self duet.Session
local function setup_buffer(self)
  local buf = self.buf
  local term_name = vim.api.nvim_buf_get_name(buf)
  vim.api.nvim_buf_set_name(buf, ("duet://%s/%s"):format(self.agent.name, self.id))
  -- Renaming leaves an unlisted buffer with the old name behind; drop it. Compare names
  -- exactly: bufnr() treats its argument as a pattern and could match another buffer.
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    if other ~= buf and vim.api.nvim_buf_get_name(other) == term_name then
      windows.delete(other)
    end
  end
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = FILETYPE
  vim.b[buf].duet_session = self.id
  set_keymaps(self)
  attach_links(self)
  vim.api.nvim_create_autocmd("BufEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: raise the float, enter terminal mode",
    callback = function()
      layout.raise(vim.api.nvim_get_current_win())
      if config().auto_insert and self:is_running() then
        start_insert(self)
      end
    end,
  })
  vim.api.nvim_create_autocmd("TermEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: Terminal mode has landed",
    callback = function()
      self.insert_pending = false
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    buffer = buf,
    desc = "duet: take back a Terminal mode that has not landed",
    callback = function()
      if self.insert_pending then
        self.insert_pending = false
        vim.cmd.stopinsert()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    buffer = buf,
    desc = "duet: drop the hidden start float once the terminal is shown",
    callback = function()
      self.exec_guard:shown(vim.api.nvim_get_current_win())
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = augroup,
    buffer = buf,
    desc = "duet: let the agent run exec, remember the terminal's height while it is hidden",
    callback = function()
      self.exec_guard:settle(self.job)
      require("duet.terminal.screen").rows(self)
    end,
  })
  -- BufUnload comes first for :bdelete, :bunload and :bwipeout, so the session is
  -- released before on_exit runs and the exit is not reported as unexpected.
  vim.api.nvim_create_autocmd("BufUnload", {
    group = augroup,
    buffer = buf,
    desc = "duet: forget the session",
    callback = function()
      release(self)
    end,
  })
end

---Read the screen until the agent is ready for the first time, so its status (duet.status) is
---"running" without a send. Nothing else: a read marks the session ready only when it is; once any
---read has (a send's), and in a loop turn whose screen was read already, this one does not read;
---a timeout while the agent still runs starts it again (a dialog at start, e.g. the folder
---trust), an exit or a release ends it silently.
---@param self duet.Session
local function watch_first_ready(self)
  self:poll(require("duet.config").get().send.ready_timeout_ms, function()
    if self.seen_ready then
      return true
    elseif self.read_at == vim.uv.now() then
      return false
    end
    local state, err = self:read()
    return state ~= nil and state.ready, err
  end, function(_, timed_out)
    if timed_out and self:is_running() and not self.seen_ready then
      watch_first_ready(self)
    end
  end, { later = true, name = "first ready" })
end

---Start the job in `win`, or hidden if `win` is nil, in the exec guard's hidden float (see
---duet.terminal.exec_guard's call_hidden()).
---@param self duet.Session
---@param plan duet.LaunchPlan
---@param win integer|nil
---@return boolean|nil ok
---@return string|nil err
local function spawn(self, plan, win)
  local env, clear_env = require("duet.launch").job_env(plan.env or {}, vim.fn.environ(), vim.o.termguicolors)
  local job_opts = {
    term = true,
    cwd = self.root,
    env = env,
    clear_env = clear_env,
    on_exit = function(_, code)
      on_exit(self, code)
    end,
  }
  local function run()
    return vim.fn.jobstart(plan.argv, job_opts)
  end
  local ok, job
  if win then
    ok, job = pcall(vim.api.nvim_win_call, win, run)
  else
    local width, height = layout.hidden_size(layout_for(self))
    local opened
    ok, job, opened = self.exec_guard:call_hidden(run, width, height)
    if opened then
      self.rows = height
    end
  end
  if not (ok and type(job) == "number" and job > 0) then
    self.exec_guard:close_float()
  end
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot start %s"):format(self.agent.name), job)
  end
  if type(job) ~= "number" or job <= 0 then
    return nil, ("terminal: cannot start %s (jobstart returned %s)"):format(self.agent.name, tostring(job))
  end
  self.job = job
  -- The loop's cached time can be from before a slow jobstart(): the quiet time of text already
  -- drawn (below) counts from now.
  vim.uv.update_time()
  self.started_at = vim.uv.now()
  self.out_tick = vim.api.nvim_buf_get_changedtick(self.buf)
  self.out_text = table.concat(vim.api.nvim_buf_get_lines(self.buf, 0, -1, false), "\n")
  self.out_at = self.started_at
  -- The buffer is new, but jobstart() can return with the agent's first output already in it
  -- (seen with Neovim 0.13 on a busy machine): that text counts as drawn, or a screen that then
  -- stays the same would never be seen drawn and wait the whole send.ready_timeout_ms.
  self.drawn = self.out_text:find("%S") ~= nil
  self.exec_guard:start(job)
  watch_first_ready(self)
  -- duet.status tracks the editor's focus once it has loaded: from the first start on, so a
  -- focus lost while the agent starts counts (#534).
  local loaded, err = pcall(require, "duet.status")
  if not loaded then
    require("duet.log").error("session %s: status: %s", self.id, err)
  end
  return true
end

---Throw away a session that never started: its buffer and run dir. The session it was to
---replace is left as it was.
---@param self duet.Session
---@param replaces? duet.Session
local function discard(self, replaces)
  if replaces then
    replaces.exec_guard:hand_over(false)
  end
  self.released = true
  require("duet.launch").remove(self.run_dir)
  -- Session.new() runs ensure_autocmds() first, so the group exists.
  windows.wipe(self.buf, augroup --[[@as integer]])
end

---Hide every other session in the current tab. A side session's float neither hides another
---terminal nor is hidden for one.
---@param self duet.Session
local function hide_others(self)
  if self.side then
    return
  end
  for _, other in pairs(sessions) do
    if other ~= self and not other.side then
      other:hide()
    end
  end
end

---Make the session the one shown in the current tab: hide the others, then give its window
---its size and share what is left among the windows beside it (see layout.take_screen()). A
---split opened while another session's split was still shown only got the room that one left
---(see 'winminwidth').
---@param self duet.Session
---@param win integer the session's window
local function take_screen(self, win)
  layout.take_screen(win, function()
    hide_others(self)
  end)
end

---Put the cursor of `win` on the last line of the session's output, at the bottom of the
---window: an agent that exited while hidden left its output there, and a new window would
---show the top of the buffer (#193).
---@param self duet.Session
---@param win integer
local function show_output_end(self, win)
  local last = require("duet.terminal.screen").last_line(self.buf)
  if last == 0 then
    return
  end
  local height = vim.fn.getwininfo(win)[1].height
  vim.api.nvim_win_call(win, function()
    vim.fn.winrestview({ lnum = last, col = 0, topline = math.max(1, last - height + 1) })
  end)
end

---@class duet.SessionOpts
---@field root? string project root (default: M.root())
---@field win? integer start the agent in this window instead of opening one
---@field hidden? boolean start the agent without showing it
---@field replaces? duet.Session the session this one takes over from (see Session:restart()): released when
---  this one is registered, in the same step, so a lookup never finds both
---@field side? string make it a side session that belongs to this (Session.side; see M.start_side())
---@field tools_off? string[] duet's MCP tools a side session's agent may not call (see duet.broker.restrict())
---@field hooks_off? string[] duet's hooks a side session's agent is not given (the same)
---@field fork? string the conversation a side session starts with a copy of, if its agent can
---@field read_only? boolean a side session's agent is kept from changing files, if it can be
---@field resume? string the conversation a restart resumes in place of the user's flag that continues the
---  most recent one, if its agent can (see Session:restart())

---Create a session and start the agent: prepare its launch plan with `duet.launch` (spec,
---adapter plan, files in the run dir) and spawn the job in a terminal buffer.
---Internal: not part of the public API, which starts sessions with |duet.open()|,
---|duet.terminal.ensure()| and the other functions in |duet-terminal|; tests may call it.
---@param agent duet.Agent
---@param opts? duet.SessionOpts
---@return duet.Session|nil session
---@return string|nil err
function Session.new(agent, opts)
  opts = opts or {}
  ensure_autocmds()
  local id = new_id()
  local root = opts.root or M.root()
  local launch = require("duet.launch")
  local options, options_err = launch.options(agent, id, root, opts.hooks_off)
  if not options then
    return nil, ("terminal: %s launch failed: %s"):format(agent.name, options_err)
  end
  options.fork, options.read_only, options.resume = opts.fork, opts.read_only, opts.resume
  -- Every side session, so its adapter leaves out the user's flags that pick a conversation.
  options.side = opts.side ~= nil or nil
  local spec = launch.spec(agent, options)
  local plan, launch_err = launch.prepare(agent, spec)
  if not plan then
    return nil, ("terminal: %s launch failed: %s"):format(agent.name, launch_err)
  end

  local buf = vim.api.nvim_create_buf(false, false)
  local self = setmetatable({
    id = id,
    agent = agent,
    root = root,
    side = opts.side,
    resumed = opts.resume,
    forked_from = not plan.fork_off and spec.fork or nil,
    run_dir = spec.run_dir,
    argv = plan.argv,
    files = vim.tbl_map(function(file)
      return file.path
    end, plan.files),
    -- None when the agent takes none of them (plan.skills_off), so their MCP prompts stay listed.
    skills = plan.skills_off and {} or vim.tbl_map(function(skill)
      return skill.name
    end, spec.skills or {}),
    hooks = hook_names(spec.hooks),
    buf = buf,
    exec_guard = require("duet.terminal.exec_guard").new({
      buf = buf,
      label = ("session %s (%s)"):format(id, agent.name),
    }),
    released = false,
    stopped = false,
    seen_ready = false,
    exit_seen = false,
    last_used = next_use(),
  }, Session)
  if opts.replaces then
    -- A restart keeps the size the user gave the split by hand.
    layout.carry(opts.replaces.buf, self.buf)
    -- Its window is handed over next, and it is released (its agent killed if not seen to
    -- run exec) once this one starts: no need to wait for exec as it leaves the window.
    opts.replaces.exec_guard:hand_over(true)
  end

  -- Start in a window when there is one, so the TUI gets its size from the start. Other
  -- windows are left alone until the job runs, so a failed start changes nothing on screen.
  local win, prev_buf, opened = opts.win, nil, false
  if win then
    prev_buf = vim.api.nvim_win_get_buf(win)
    -- The window can refuse the buffer, e.g. it sets 'winfixbuf' (E1513).
    local set_ok, set_err = pcall(vim.api.nvim_win_set_buf, win, self.buf)
    if not set_ok then
      discard(self, opts.replaces)
      return nil,
        require("duet.util").error_line(("terminal: cannot start %s in window %d"):format(agent.name, win), set_err)
    end
    -- A window duet opened keeps its layout. Any other window, e.g. one of the user's that
    -- showed the terminal, is not made a split: duet would size it as one.
    layout.adopt(win)
  elseif not opts.hidden then
    local open_err
    win, open_err = layout.open(self.buf, title(self), layout_for(self))
    if not win then
      discard(self, opts.replaces)
      return nil, open_err
    end
    opened = true
  end

  local started, err = spawn(self, plan, win)
  if not started then
    if opened then
      -- opened: layout.open() gave a window.
      windows.close(win --[[@as integer]])
    elseif win then
      -- Put the previous buffer back, or an empty one if it is gone, so deleting ours
      -- below does not close a window we were lent.
      windows.give_back(win, prev_buf)
    end
    discard(self, opts.replaces)
    return nil, err
  end
  require("duet.log").debug("session %s: started %s in %s", id, table.concat(launch.redact(plan.argv), " "), root)
  sessions[id] = self
  if opts.side and (opts.tools_off or opts.hooks_off) then
    require("duet.broker").restrict(id, {
      tools = opts.tools_off,
      hooks = opts.hooks_off,
      why = "turned off in this side session, which belongs to " .. opts.side,
    })
  end
  if opts.replaces then
    release(opts.replaces)
  end
  setup_buffer(self)
  require("duet.watch").refresh()
  if win then
    take_screen(self, win)
    layout.raise(win)
  end
  return self
end

---The session's name for the user: the agent's, with "(side)" after it for a side session.
---@return string
function Session:label()
  return self.side and ("%s (side)"):format(self.agent.name) or self.agent.name
end

---@class duet.SessionDetail
---@field code? integer the agent's exit code, once it has exited
---@field stopped boolean duet stopped the agent while it ran (stop, restart, wiping the buffer)
---@field was_ready boolean the agent's TUI has been ready for input at least once

---The session's lifecycle state (see duet.SessionState), and the details of how it got
---there. The one place that reads the lifecycle fields (`job`, `exit_code`, `exit_seen`,
---`released`, `stopped`, `seen_ready`); other code asks this, or Session:is_running(). A
---released session is "released" even while its job is still being stopped.
---@return duet.SessionState state
---@return duet.SessionDetail detail
function Session:state()
  local detail = { code = self.exit_code, stopped = self.stopped, was_ready = self.seen_ready }
  if self.released then
    return "released", detail
  elseif self.job then
    return self.seen_ready and "running" or "starting", detail
  elseif self.exit_seen then
    return "exited_seen", detail
  end
  return "exited", detail
end

---Whether the agent is still running: its session is "starting" or "running" (see
---Session:state()). A released session is not, even while its job is being stopped.
---@return boolean
function Session:is_running()
  local state = self:state()
  return state == "starting" or state == "running"
end

---The session's window in the current tab, if it is shown there.
---@return integer|nil
function Session:window()
  if not vim.api.nvim_buf_is_valid(self.buf) then
    return nil
  end
  local tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(self.buf)) do
    if not self.exec_guard:is_float(win) and vim.api.nvim_win_get_tabpage(win) == tab then
      return win
    end
  end
  return nil
end

---Whether duet is making the agent draw its screen again (see duet.terminal.repaint): a tab
---close took the tabline away in this turn, or the repaint is under way. A paste now would be drawn for the old
---screen.
---@return boolean
function Session:repainting()
  return require("duet.terminal.repaint").active(self)
end

---Whether the session is shown in the current tab.
---@return boolean
function Session:is_visible()
  return self:window() ~= nil
end

---Whether the session is shown in the current tab, and not as a float under another session's. With
---`terminal.layout = "float"` the project's terminal and a side session's take the same place (see
---layout.raise()): a toggle brings the one below up.
---@return boolean
function Session:is_on_top()
  local win = self:window()
  return win ~= nil and not layout.covered(win)
end

---Whether the user can see the session in the current tab: Session:is_on_top(), and when it is a
---split without the cursor, not behind another session's float.
---@return boolean
function Session:is_in_view()
  local win = self:window()
  return win ~= nil and self:is_on_top() and (win == vim.api.nvim_get_current_win() or not layout.behind_float(win))
end

---Why the session's agent no longer runs in its terminal, or nil while it does.
---@return string|nil err the agent exited, or was stopped
function Session:ended()
  local _, detail = self:state()
  if self:is_running() and vim.api.nvim_buf_is_valid(self.buf) then
    return nil
  end
  local name = self.agent.name
  if detail.stopped then
    return ("terminal: %s was stopped"):format(name)
  elseif detail.was_ready then
    return ("terminal: %s exited"):format(name)
  end
  return ("terminal: %s exited before it was ready for input"):format(name)
end

---Whether the start-up wait of an adapter without read_screen is over (see Session:read): the
---terminal has drawn some text since the job started and then shown no new text for
---START_QUIET_MS, or `send.ready_timeout_ms` has passed since the job started (logged once).
---Each call samples the buffer: its text, read when its changedtick moved, so a redraw of the
---same text (a cursor blink, a change of colours) is not new output. The quiet time is measured
---between calls (the first ready watch reads every READY_POLL_MS from the start).
---@param self duet.Session
---@return boolean done
local function start_up_done(self)
  local now = vim.uv.now()
  local started_at = self.started_at or now
  if vim.api.nvim_buf_is_valid(self.buf) then
    local tick = vim.api.nvim_buf_get_changedtick(self.buf)
    if tick ~= self.out_tick then
      self.out_tick = tick
      -- Only new text counts: a redraw of the same text, or a resize of a blank terminal, also
      -- moves the changedtick.
      local text = table.concat(vim.api.nvim_buf_get_lines(self.buf, 0, -1, false), "\n")
      if text ~= self.out_text then
        self.out_text = text
        self.out_at = now
        self.drawn = self.drawn or text:find("%S") ~= nil
      end
    end
  end
  if self.drawn and now - (self.out_at or started_at) >= START_QUIET_MS then
    return true
  end
  local cap_ms = require("duet.config").get().send.ready_timeout_ms
  if now - started_at < cap_ms then
    return false
  end
  -- With no wait at all (a cap of 0), taking the agent as ready is no news.
  if not self.quiet_logged and cap_ms > 0 then
    self.quiet_logged = true
    require("duet.log").warn(
      "session %s: %s after %d ms (send.ready_timeout_ms): taking the agent as ready",
      self.id,
      -- Said against START_QUIET_MS: a cap below it ends the wait of a screen drawn once.
      self.drawn and ("output never quiet for %d ms"):format(START_QUIET_MS) or "no output",
      cap_ms
    )
  end
  return true
end

---The agent's state on its terminal's screen, in one read: one snapshot of the screen (its
---height read once, see duet.terminal.screen) and one adapter call (`read_screen`, see
---duet.agents.read_screen). An adapter without it can't tell anything from the screen, which
---is not read: until the agent is first seen ready, it is starting up (not ready) until its
---terminal has drawn some output and then shown nothing new for START_QUIET_MS, or at most
---`send.ready_timeout_ms` from the job's start (then it is taken as ready, with a log line);
---from then on it is ready whenever it runs. Records whether the agent has been ready.
---@return duet.ScreenState|nil state
---@return string|nil err the agent is gone, or the adapter's read_screen failed
function Session:read()
  local err = self:ended()
  if err then
    return nil, err
  end
  local agent = self.agent
  if not agent.read_screen then
    if not self.seen_ready then
      if not start_up_done(self) then
        return { ready = false, reason = "starting up" }
      end
      -- The wait is over for good: no copy of the start-up screen stays on the session.
      self.out_text = nil
      self.seen_ready = true
      vim.schedule(function()
        status_changed(self)
      end)
    end
    return { ready = true }
  end
  self.read_at = vim.uv.now()
  self.read_state = nil
  self.read_tick = vim.api.nvim_buf_is_valid(self.buf) and vim.api.nvim_buf_get_changedtick(self.buf) or nil
  local snapshot = require("duet.terminal.screen").snapshot(self)
  local state, read_err = require("duet.agents").read_screen(agent, snapshot.lines)
  self.last_screen = { rows = snapshot.rows, lines = #snapshot.lines }
  self.read_state = state
  if not state then
    return nil, "terminal: " .. read_err
  end
  if state.ready and not self.seen_ready then
    self.seen_ready = true
    -- On a later turn: a send's ready step reads the screen, and the status's listeners and
    -- autocmds must not run inside it.
    vim.schedule(function()
      status_changed(self)
    end)
  end
  return state
end

---The agent's state on its terminal's screen (see Session:read), at most one read per event-loop
---turn: the state a read in this turn gave, else a new read. A read is reused only in the same
---millisecond of vim.uv.now() and while the terminal shows nothing new since (its buffer's
---changedtick), so a later turn that took in output reads again.
---@return duet.ScreenState|nil state
---@return string|nil err the agent is gone, or the adapter's read_screen failed
function Session:read_once()
  local err = self:ended()
  if err then
    return nil, err
  end
  if
    self.read_state
    and self.read_at == vim.uv.now()
    and self.read_tick ~= nil
    and vim.api.nvim_buf_is_valid(self.buf)
    and vim.api.nvim_buf_get_changedtick(self.buf) == self.read_tick
  then
    return self.read_state
  end
  return self:read()
end

---Whether the agent's TUI accepts input now, as the adapter tells from the terminal's screen
---(see Session:read): false while it starts up or shows a dialog. An agent whose adapter can't
---tell is ready whenever it runs once its start-up wait is over (see Session:read).
---@return boolean|nil ready
---@return string|nil err the agent is gone, or the adapter's read_screen failed
function Session:is_ready()
  local state, err = self:read()
  if not state then
    return nil, err
  end
  return state.ready
end

---What the agent's input box holds now, as the adapter reads it from the terminal's screen
---(see Session:read): nil if no input box is on screen, or if the adapter can't read it (see
---duet.agents.reads_input), the agent is gone, or the adapter failed (`err` tells which of
---the last two).
---@return string|nil input
---@return string|nil err
function Session:input()
  if not require("duet.agents").reads_input(self.agent) then
    return nil
  end
  local state, err = self:read()
  if not state then
    return nil, err
  end
  return state.input
end

---Call `check` now (or with `opts.later`, after one interval) and then every 50 ms,
---without blocking, until it returns true or an error, then call `cb` with that error.
---After `timeout_ms`, `cb` gets `timed_out = true` instead. See duet.util.poll, which this
---runs on. When the session is released (stopped, restarted, its buffer wiped), its
---pending polls end at once (see duet.Poll:fail): their timers close, and their `cb`
---gets, on the next event-loop turn, the error that says why the agent no longer runs,
---unless the caller cancels the poll first. The same holds for a poll started on a
---session already released, without a check.
---@param timeout_ms integer
---@param check fun(): boolean|nil, string|nil
---@param cb fun(err?: string, timed_out?: boolean)
---@param opts? duet.PollOpts `interval_ms` is ignored; `name` defaults to "terminal"
---@return duet.Poll poll cancelling it means `cb` is never called
function Session:poll(timeout_ms, check, cb, opts)
  opts = opts or {}
  local poll
  poll = require("duet.util").poll(timeout_ms, check, function(err, timed_out)
    if poll and pending_polls[self] then
      pending_polls[self][poll] = nil
    end
    cb(err, timed_out)
  end, {
    -- Released before this poll started: it ends below, with no check.
    later = opts.later or self.released,
    interval_ms = READY_POLL_MS,
    name = opts.name or "terminal",
  })
  if not poll:pending() then
    return poll
  end
  if self.released then
    poll:fail(self:ended() or ("terminal: %s was stopped"):format(self.agent.name))
    return poll
  end
  local polls = pending_polls[self] or {}
  pending_polls[self] = polls
  -- Forget the polls their callers cancelled.
  for other in pairs(polls) do
    if not other:pending() then
      polls[other] = nil
    end
  end
  polls[poll] = true
  return poll
end

---Options of Session:when_ready: those of Session:poll, and
---@class duet.ReadyOpts : duet.PollOpts
---@field empty_input? boolean ready also needs an input box that holds no text (a submitting
---  send: its text would be added to the user's and submitted with it)

---Call `cb` once the agent's TUI accepts input (see Session:read), with the read that found
---it ready, so the caller need not read the screen again. A read made earlier in the same
---event-loop turn is reused (Session:read_once). Polls without blocking (`opts` as
---for Session:poll); `cb` gets an error after `timeout_ms` (with `timed_out` set), or if
---the job exits or is stopped first. On a timeout, `cb` also gets why the adapter last said
---the agent was not ready (`reason`, nil when it gave none), which the error names too, and
---the log gets it (at debug level) with the size of the screen it read. With
---`opts.empty_input`, a ready read whose input box holds text (duet.send.box.holds_text) is
---not ready either, with the reason duet.send.box.holds_text_reason (it starts with
---duet.send.box.INPUT_HOLDS_TEXT and quotes the text): a submitting send waits for the user to
---clear or submit their text.
---@param timeout_ms integer
---@param cb fun(err?: string, timed_out?: boolean, state?: duet.ScreenState, reason?: string)
---@param opts? duet.ReadyOpts
---@return duet.Poll poll cancelling it means `cb` is never called
function Session:when_ready(timeout_ms, cb, opts)
  local box = require("duet.send.box")
  local empty_input = opts and opts.empty_input
  -- holds_text: the last read was ready but its box held text, so the reason is duet's own,
  -- not the adapter's; it picks the error's hint.
  local last, reason, holds_text
  return self:poll(timeout_ms, function()
    local state, err = self:read_once()
    last = state
    holds_text = false
    if not state then
      return nil, err
    end
    reason = not state.ready and state.reason or nil
    if state.ready and empty_input and box.holds_text(state.input) then
      reason = box.holds_text_reason(state.input)
      holds_text = true
      return false
    end
    return state.ready
  end, function(err, timed_out)
    if timed_out then
      local screen = self.last_screen or { rows = 0, lines = 0 }
      require("duet.log").debug(
        "session %s: not ready for input after %d ms: %s (screen: %d rows, %d lines)",
        self.id,
        timeout_ms,
        reason or "no reason given",
        screen.rows,
        screen.lines
      )
      local hint = holds_text and "clear or submit it in the terminal, then try again"
        or "answer its prompt in the terminal, then try again"
      err = ("terminal: %s is not ready for input after %d ms%s (%s)"):format(
        self.agent.name,
        timeout_ms,
        reason and (": " .. require("duet.util").shorten(reason, require("duet.util").REASON_CHARS)) or "",
        hint
      )
    end
    cb(err, timed_out, not err and last or nil, timed_out and reason or nil)
  end, opts)
end

---Write `data` to the agent's terminal job, as typed input.
---@param data string
---@return boolean|nil ok
---@return string|nil err the agent no longer runs (see Session:ended), or the write failed
function Session:write(data)
  local ended = self:ended()
  if ended then
    return nil, ended
  end
  -- What the agent shows changes with what it reads: no later read_once() reuses a read from
  -- before.
  self.read_state = nil
  local ok, err = pcall(vim.api.nvim_chan_send, self.job, data)
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot write to %s"):format(self.agent.name), err)
  end
  return true
end

---Show the session in the current tab, hiding any other duet session there (a side session's
---float hides none and stays). A float goes over the
---other terminal floats, but under the one with the cursor. Focus does not move.
---@return integer|nil win
---@return string|nil err
function Session:show()
  self.last_used = next_use()
  -- Read before the window opens: its BufWinEnter marks the exit seen.
  local unseen_exit = self:state() == "exited"
  local win = self:window()
  if not win then
    local err
    win, err = layout.open(self.buf, title(self), layout_for(self))
    if not win then
      return nil, err
    end
    take_screen(self, win)
    if unseen_exit then
      show_output_end(self, win)
    end
  end
  layout.raise(win)
  if self:state() == "exited" then
    self.exit_seen = true
  end
  return win
end

---Show the session and move the cursor into it (in terminal mode with `auto_insert`).
---@return integer|nil win
---@return string|nil err
function Session:focus()
  local win, err = self:show()
  if not win then
    return nil, err
  end
  vim.api.nvim_set_current_win(win)
  if config().auto_insert and self:is_running() then
    start_insert(self)
  end
  return win
end

---Hide the session's window in the current tab. The job keeps running.
---@param win? integer the window to close, when the session is shown in more than one
---(e.g. a split and a float); default: the current window when it shows the session (the
---one the user hides it from, #500), else Session:window(). A window that does not show the
---session, or is in another tab, is left alone
---@return boolean|nil ok
---@return string|nil err e.g. E11 in the command-line window
function Session:hide(win)
  if not win then
    local current = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_get_buf(current) == self.buf and not self.exec_guard:is_float(current) then
      win = current
    else
      win = self:window()
    end
  end
  if
    not win
    or not vim.api.nvim_win_is_valid(win)
    or vim.api.nvim_win_get_buf(win) ~= self.buf
    or vim.api.nvim_win_get_tabpage(win) ~= vim.api.nvim_get_current_tabpage()
  then
    return true
  end
  local ok, err = windows.close_window(win, self.buf)
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot hide %s"):format(self.agent.name), err)
  end
  return true
end

---Hide one of the session's windows, as Session:hide does, and give back a function that
---shows it again: a float that is not the session's only window in the tab is opened again
---as it was (with duet's float layout only when duet gave it one), since Session:show() would
---find the other window; any other window, or that float once the session is no longer shown
---in the tab, comes back through Session:show(). The restore does not move the focus.
---@param win integer the window to hide
---@return (fun(): integer|nil, string|nil)|nil restore gives the window shown again, or nil and why
---@return string|nil err as for Session:hide
function Session:hide_restorable(win)
  local float_config, duet_float
  if vim.api.nvim_win_is_valid(win) and require("duet.util").is_float(win) and self:window() ~= win then
    float_config = vim.api.nvim_win_get_config(win)
    duet_float = layout.of(win) == "float"
  end
  local ok, err = self:hide(win)
  if not ok then
    return nil, err
  end
  return function()
    if not (float_config and self:is_visible()) then
      return self:show()
    end
    local opened, float = pcall(vim.api.nvim_open_win, self.buf, false, float_config)
    if not opened then
      local msg = require("duet.util").error_line("terminal: cannot show the floating terminal again", float)
      require("duet.log").warn("%s", msg)
      return nil, msg
    end
    if duet_float then
      layout.adopt(float)
    end
    return float
  end
end

---Show the session if it is hidden in the current tab, or under another session's float; hide it
---otherwise.
---@return boolean|nil ok
---@return string|nil err
function Session:toggle()
  if self:is_on_top() then
    return self:hide()
  end
  local win, err = self:focus()
  return win and true, err
end

---Modes whose buffer-local mappings are taken off a terminal that can't be wiped yet.
local MAP_MODES = { "n", "x", "s", "o", "i", "c", "t" }

---Take the duet state off a stopped session's buffer that can't be wiped yet: it is no
---longer the session's terminal (`b:duet_session`) and duet's keys (those whose `desc`
---starts with "duet:") are unmapped. Other buffer-local mappings stay.
---@param self duet.Session
local function forget_buffer(self)
  local buf = self.buf
  vim.b[buf].duet_session = nil
  for _, mode in ipairs(MAP_MODES) do
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
      if map.desc and vim.startswith(map.desc, "duet:") then
        pcall(vim.api.nvim_buf_del_keymap, buf, mode, map.lhs)
      end
    end
  end
end

---Session:stop(), with why the buffer could not be wiped as it came.
---@param self duet.Session
---@return true|nil ok
---@return string|nil err
local function stop(self)
  release(self)
  if vim.api.nvim_buf_is_valid(self.buf) then
    close_windows(self)
    -- A session comes from Session.new(), which runs ensure_autocmds() first.
    local ok, err = windows.wipe(self.buf, augroup --[[@as integer]])
    if not ok then
      forget_buffer(self)
      return nil, err
    end
  end
  return true
end

---Stop the agent and wipe its buffer. The run dir is removed. The agent is stopped even
---if the buffer can't be wiped (e.g. E11 in the command-line window): the buffer is then
---no longer the session's terminal, has none of its keys, and is wiped later (see
---duet.terminal.windows' wipe()).
---@return boolean|nil ok
---@return string|nil err the buffer could not be wiped yet
function Session:stop()
  local ok, err = stop(self)
  if not ok then
    return nil, require("duet.util").error_line(("terminal: cannot close %s's buffer"):format(self.agent.name), err)
  end
  return true
end

---Start a new session for the same agent and root, then stop this one. The new session
---takes over this one's window if it is shown, and starts hidden otherwise; focus does not
---move. Reads the adapter and config again. This one is released as the new one is
---registered, so a lookup by agent and project finds the new one from then on, while this
---one's job is still being stopped. If the new session fails to start, this one is left as
---it was. When this one's buffer can't be wiped yet (see Session:stop()), the new session
---is returned with a warning that says so. A side session is not restarted: its owner would be
---left with the old one. The new session resumes this one's conversation by id (`spec.resume`), when
---duet knows it and it has had a turn: an adapter with `capabilities.resume` puts that in place of
---a flag of the user's `args` that continues the most recent conversation, which could be a
---review's side conversation. Before any hook has reported one, that is the conversation this
---session was started to resume (`self.resumed`), so a second restart resumes it too; a reported
---one wins, also an empty one (after `/clear`), which resumes none.
---@return duet.Session|nil session the new session
---@return string|nil err why the new session did not start, or, with a session, a warning:
---  the old buffer is wiped later
function Session:restart()
  if self.side then
    return nil,
      ("terminal: a side session is not restarted: it belongs to %s, which can start a new one"):format(self.side)
  end
  local agent, err = require("duet.agents").get(self.agent.name)
  if not agent then
    return nil, err
  end
  local win = self:window()
  local resume = self.resumed
  if self.conversation_id ~= nil then
    resume = not self.conversation_empty and self.conversation_id or nil
  end
  if resume then
    require("duet.log").debug("terminal: restarting %s: its conversation is %s", self.id, resume)
  end
  local new, new_err =
    Session.new(agent, { root = self.root, win = win, hidden = win == nil, replaces = self, resume = resume })
  if not new then
    return nil, new_err
  end
  local stopped, stop_err = stop(self)
  if not stopped then
    return new, ("terminal: restarted %s; its old buffer is wiped once it can be: %s"):format(self.agent.name, stop_err)
  end
  return new
end

-- Module API ----------------------------------------------------------------

---Session by id (see `b:duet_session`).
---@param id string
---@return duet.Session|nil
function M.get(id)
  return sessions[id]
end

---The session whose terminal `buf` is, or nil for any other buffer. Other modules ask
---this rather than read `b:duet_session`. A session whose agent exited is still returned
---while its terminal is kept; a released (stopped or wiped) session, or an invalid
---buffer, gives nil.
---@param buf integer 0 for the current buffer
---@return duet.Session|nil
function M.session_of(buf)
  if buf ~= 0 and not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local id = vim.b[buf].duet_session
  return id and sessions[id] or nil
end

---The layout duet gave `win` for a terminal ("float", "right", "left" or "bottom"), or nil
---for a window it never did, e.g. a split of the user's that shows the terminal. A float
---a session starts in counts as "float". The window keeps its layout while it shows
---another buffer. Other modules ask this rather than read `w:duet_layout`. An invalid
---window gives nil.
---@param win integer 0 for the current window
---@return "float"|"right"|"left"|"bottom"|nil
function M.layout_of(win)
  return layout.of(win)
end

---All sessions, most recently used first; with `{ side = false }` without the side sessions.
---@param opts? { side?: boolean }
---@return duet.Session[]
function M.list(opts)
  local list = vim.tbl_values(sessions)
  if opts and opts.side == false then
    list = vim.tbl_filter(function(session)
      return session.side == nil
    end, list)
  end
  table.sort(list, function(a, b)
    return a.last_used > b.last_used
  end)
  return list
end

---The session of `agent` for `root`, never a side session.
---@param name string agent name
---@param root string
---@return duet.Session|nil
function M.find(name, root)
  for _, session in ipairs(M.list({ side = false })) do
    if session.agent.name == name and session.root == root then -- convention-ok: agent-name: a lookup by the name asked for
      return session
    end
  end
  return nil
end

---The session for the current context: the one in the current buffer, else the most
---recently used one for the current project root. Never a side session, also in its terminal.
---Never creates a session.
---@return duet.Session|nil
function M.current()
  local here = M.session_of(0)
  if here and not here.side then
    return here
  end
  local root = M.root()
  for _, session in ipairs(M.list({ side = false })) do
    if session.root == root then
      return session
    end
  end
  return nil
end

---The visible duet session in the current tab, if any, side sessions left out.
---@return duet.Session|nil
local function visible()
  for _, session in ipairs(M.list({ side = false })) do
    if session:is_visible() then
      return session
    end
  end
  return nil
end

---The session that commands act on: `name`'s session for the current root, or with no
---name the visible one, then current(). Never a side session. Never starts a session; one
---started for the commands gets the root `root()`.
---@param name? string agent name
---@return duet.Session|nil
function M.target(name)
  if name then
    return M.find(name, M.root())
  end
  return visible() or M.current()
end

local target = M.target

---Carry out `request` for `name`'s session (see duet.terminal.lifecycle): what it does
---depends only on the session's state (Session:state()) and whether it is shown on top.
---@param request duet.SessionRequest
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
local function handle(request, name)
  local session, err = target(name), nil
  ---@type duet.SessionLookup
  local state = session and session:state() or "none"
  -- A terminal under a side session's float is brought up by a toggle, not hidden.
  local decision = lifecycle.decide(request, state, session ~= nil and session:is_on_top())

  ---Show or focus the session as the decision says.
  ---@return boolean|nil ok
  ---@return string|nil err
  local function present()
    if not decision.show then
      return true
    end
    ---@cast session -? -- called once there is a session
    local win, show_err
    if decision.show == "focus" then
      win, show_err = session:focus()
    else
      win, show_err = session:show()
    end
    return win ~= nil, show_err
  end

  -- Every act but "start" (state "none") has a session.
  ---@cast session -?
  if decision.act == "hide" then
    local ok, hide_err = session:hide()
    if not ok then
      return nil, hide_err
    end
    return session
  elseif decision.act == "fail" then
    local ok, show_err = present()
    if not ok then
      return nil, show_err
    end
    return nil, ("terminal: %s exited: see its terminal, then try again"):format(session.agent.name)
  elseif decision.act == "restart" then
    session, err = session:restart()
    if session and err then
      -- With a session, the error is a warning: the old buffer is wiped later. Show it
      -- now, so that a failed present() below does not lose it.
      require("duet.util").notify(err, vim.log.levels.WARN)
    end
  elseif decision.act == "start" then
    local agent
    agent, err = require("duet.agents").get(name)
    session = nil
    if agent then
      session, err = Session.new(agent, { hidden = decision.show == nil })
    end
  end
  if not session then
    return nil, err
  end
  -- The session started or restarted above, or the one found.
  local ok, show_err = present()
  if not ok then
    return nil, show_err
  end
  return session
end

---Open and focus the agent's session for the current root, starting it if needed.
---A session whose agent has exited is restarted, unless its terminal has not been seen
---since the exit: then it is shown, so the agent's last output can be read.
---@param name? string agent name (default: the current session's agent, else the `agent` option)
---@return duet.Session|nil
---@return string|nil err
function M.open(name)
  return handle("open", name)
end

---The agent's running session for the current root, started if there is none, or restarted
---if its agent has exited. Focus does not move. As with M.open, an exited session whose
---terminal has not been seen since the exit is not restarted: it is shown, so the agent's
---last output can be read, and an error is returned.
---@param name? string agent name (default: the current session's agent, else the `agent` option)
---@param opts? { show?: boolean } show the session if this call starts it (default: false)
---@return duet.Session|nil
---@return string|nil err
function M.ensure(name, opts)
  return handle((opts or {}).show and "send" or "ensure", name)
end

---@class duet.SideOpts
---@field owner string what the session belongs to, as the user and the agent read it, e.g. "a review"
---@field agent? string agent name (default: the agent of `fork`, else of the target session, else the `agent` option)
---@field root? string project root (default: M.root())
---@field hidden? boolean start the agent without showing it
---@field tools_off? string[] names of duet's MCP tools the agent may not call: a call fails and says why
---@field hooks_off? string[] names of duet's hooks the agent is not given; one it runs gives no decision
---@field fork? duet.Session start with a copy of this session's conversation, which goes on undisturbed
---  (see conversation_of()); else fresh. The new session's `forked_from` says which it was
---@field read_only? boolean keep the agent's own tools from changing files, for an agent that can do so
---  (`capabilities.read_only`); its shell still can

---Whether `value` is nil or a list of strings.
---@param value any
---@return boolean
local function is_names(value)
  return value == nil
    or vim.islist(value) and vim.iter(value):all(function(name)
      return type(name) == "string"
    end)
end

---The conversation of `from` that a side session of `agent` in `root` can start with a copy of. Nil when
---there is none: `from` no longer runs, is another agent's or another project's (an agent keeps its
---conversations per directory), has had no turn yet, or has not said its conversation's id.
---@param from duet.Session|nil
---@param agent duet.Agent
---@param root string
---@return string|nil id
local function conversation_of(from, agent, root)
  if not from or not from:is_running() or from.conversation_empty or from.agent.name ~= agent.name then -- convention-ok: agent-name: the same agent, whichever it is
    return nil
  end
  if from.root ~= root and vim.uv.fs_realpath(from.root) ~= vim.uv.fs_realpath(root) then
    return nil
  end
  return from.conversation_id
end

---Start a side session: a session of an agent next to the project's, for a feature that keeps it
---(by the session returned, or its id) and shows, sends to and stops it itself. The commands and
---the lookups (M.find(), M.current(), M.target()) never reach it. Its terminal is a float sized by
---`terminal.float`, whatever `terminal.layout` is, next to the project's terminal. Always starts a
---new one; focus does not move. Throws on invalid options.
---@param opts duet.SideOpts
---@return duet.Session|nil session
---@return string|nil err
function M.start_side(opts)
  vim.validate("opts", opts, "table")
  vim.validate("opts.owner", opts.owner, function(owner)
    return type(owner) == "string" and vim.trim(owner) ~= ""
  end, "non-blank string")
  vim.validate("opts.agent", opts.agent, "string", true)
  vim.validate("opts.root", opts.root, "string", true)
  vim.validate("opts.hidden", opts.hidden, "boolean", true)
  vim.validate("opts.tools_off", opts.tools_off, is_names, "list of strings")
  vim.validate("opts.hooks_off", opts.hooks_off, is_names, "list of strings")
  vim.validate("opts.fork", opts.fork, "table", true)
  vim.validate("opts.read_only", opts.read_only, "boolean", true)
  local main = opts.fork or target()
  local agent, err = require("duet.agents").get(opts.agent or (main and main.agent.name))
  if not agent then
    return nil, err
  end
  local root = opts.root and vim.fs.normalize(vim.fs.abspath(opts.root), { expand_env = false }) or M.root()
  return Session.new(agent, {
    side = opts.owner,
    root = root,
    fork = conversation_of(opts.fork, agent, root),
    read_only = opts.read_only,
    hidden = opts.hidden,
    tools_off = opts.tools_off,
    hooks_off = opts.hooks_off,
  })
end

---Hide the session if it is visible in the current tab, otherwise open it.
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.toggle(name)
  return handle("toggle", name)
end

---Hide the session, or stop it with `opts.stop`.
---@param opts? { stop?: boolean, agent?: string }
---@return boolean|nil ok
---@return string|nil err
function M.close(opts)
  opts = opts or {}
  local session = target(opts.agent)
  if not session then
    if opts.agent then
      return nil, ("terminal: no %s session for this project"):format(opts.agent)
    end
    return nil, "terminal: no agent session"
  end
  if opts.stop then
    return session:stop()
  end
  return session:hide()
end

---Restart the session, or start one if there is none. When the old buffer can't be wiped
---yet (see Session:stop()), that is shown as a warning.
---@param name? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.restart(name)
  local session = target(name)
  if not session then
    return M.open(name)
  end
  local new, err = session:restart()
  if not new then
    return nil, err
  end
  if err then
    -- Before focusing, so that a failed focus does not lose it.
    require("duet.util").notify(err, vim.log.levels.WARN)
  end
  local win, focus_err = new:focus()
  if not win then
    return nil, focus_err
  end
  return new
end

---Stop every session and remove its run dir, synchronously. Runs on VimLeavePre.
function M.stop_all()
  for _, session in ipairs(M.list()) do
    release(session)
  end
end

-- Command handlers ------------------------------------------------------------

---Wrap an API function that takes an agent name as a :Duet subcommand handler.
---@param fn fun(name?: string): any, string?
---@return fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
local function with_agent(fn)
  return function(args)
    local result, err = fn(args[1])
    if result == nil then
      return nil, err
    end
    return true
  end
end

---`:Duet toggle [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_toggle = with_agent(M.toggle)

---`:Duet open [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_open = with_agent(M.open)

---`:Duet restart [agent]`. Returns `true`, or `nil` and an error.
---@type fun(args: string[], opts?: duet.CommandOpts): boolean|nil, string|nil
M.cmd_restart = with_agent(M.restart)

---`:Duet[!] close [agent]`: hide the session, or stop it with `!`.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil
---@return string|nil err
function M.cmd_close(args, opts)
  return M.close({ stop = (opts or {}).bang, agent = args[1] })
end

---What `:Duet info` shows of `session`: its id, what a side session belongs to, agent and state,
---status (duet.status), root, run dir, the
---agent's conversation id when known, command line (secrets hidden, long words cut: see duet.launch's redact()) and files.
---@param session duet.Session
---@return string[]
local function info_lines(session)
  local state, detail = session:state()
  if detail.code then
    state = ("%s, code %d"):format(state, detail.code)
  end
  local lines = {
    "session: " .. session.id,
    ("agent:   %s (%s)"):format(session.agent.name, state),
    "status:  " .. require("duet.status").text(require("duet.status").get(session), { icons = false }),
    "root:    " .. session.root,
    "run dir: " .. session.run_dir,
  }
  if session.side then
    table.insert(lines, 2, "side:    belongs to " .. session.side)
  end
  if session.conversation_id then
    lines[#lines + 1] = "conv id: " .. session.conversation_id
  end
  lines[#lines + 1] = "argv:"
  for _, word in ipairs(require("duet.launch").redact(session.argv)) do
    lines[#lines + 1] = "  " .. word
  end
  lines[#lines + 1] = "files:" .. (#session.files == 0 and " none" or "")
  for _, path in ipairs(session.files) do
    lines[#lines + 1] = "  " .. path
  end
  return lines
end

---`:Duet info [agent]`: show the session commands act on (see M.target()), then the side sessions
---of its project (of the current one without it), of `agent` when given.
---@param args string[]
---@return boolean|nil
---@return string|nil err
function M.cmd_info(args)
  local name = args[1]
  local session = target(name)
  local blocks = { session and table.concat(info_lines(session), "\n") }
  local root = session and session.root or M.root()
  for _, other in ipairs(M.list()) do
    local asked = not name or other.agent.name == name -- convention-ok: agent-name: a lookup by the name asked for
    if other.side and other.root == root and asked then
      blocks[#blocks + 1] = table.concat(info_lines(other), "\n")
    end
  end
  if #blocks == 0 then
    if name then
      return nil, ("terminal: no %s session for this project"):format(name)
    end
    return nil, "terminal: no agent session"
  end
  vim.api.nvim_echo({ { table.concat(blocks, "\n\n") } }, true, {})
  return true
end

return M
