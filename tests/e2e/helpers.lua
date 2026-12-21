-- Helpers for the acceptance suite (tests/e2e/). Load with
-- `local e = dofile("tests/e2e/helpers.lua")`. They build on the shared test helpers
-- (tests/helpers.lua) and run in the test runner: each drives a child Neovim the way a user
-- does, with duet set up and the fake agent (tests/e2e/fixtures/fake_agent.lua) as its agent.
--
-- A case drives duet only through user entry points (`:Duet …`, keys, clicks, setup() and
-- the documented API); reading state for assertions through the API is fine. Every wait
-- polls a condition, with a timeout scaled by $DUET_TEST_TIMEOUT_SCALE.

local h = dofile("tests/helpers.lua")
local MiniTest = require("mini.test")

local E = {}

---Default timeout of the waits in milliseconds, before scaling (see `h.timeout`).
E.TIMEOUT = 5000

---Screen size of the child.
E.COLUMNS = 120
E.LINES = 40

---What the `claude` of `E.claude_on_path` prints for `--version`.
E.CLAUDE_VERSION = "2.1.999 (Claude Code)"

---What the `claude` of `E.claude_on_path` prints for `auth status`: signed in.
E.CLAUDE_AUTH_STATUS = '{"loggedIn":true,"authMethod":"claude.ai","email":"user@example.com"}'

---The fake agent's script, absolute.
E.FAKE_AGENT = vim.fn.fnamemodify("tests/e2e/fixtures/fake_agent.lua", ":p")

---Where a failed case leaves its artifacts: one directory per case.
---@return string
function E.artifacts_dir()
  local dir = vim.env.DUET_E2E_ARTIFACTS
  if not dir or dir == "" then
    dir = ".tests/e2e-artifacts"
  end
  return vim.fn.fnamemodify(dir, ":p")
end

---@class duet.e2e.ChildOpts
---@field env? table<string, string> environment of the child Neovim
---@field agent_env? table<string, string> environment of the fake agent (FAKE_AGENT_*, see its script)
---@field config? table options for require("duet").setup(), over `{ agent = "fake" }`
---@field claude? boolean run the real Claude adapter, `agent = "claude"`, with the fake agent in
---  its Claude-like mode (FAKE_AGENT_MODE=claude) as its `cmd`, instead of the generic fake
---@field codex? boolean also set up the real Codex adapter, with the fake agent in its Codex-like
---  mode (FAKE_AGENT_MODE=codex) as its `cmd`: `agent = "codex"`, or, with `claude` too, a
---  second agent beside Claude whose files are its own (`E.record_path(child, "codex")`, …)
---@field opencode? boolean run the real opencode adapter, `agent = "opencode"`, with the fake agent
---  in its opencode-like mode (FAKE_AGENT_MODE=opencode) as its `cmd` (not with `claude` or `codex`)
---@field bare? boolean start the child as a user's Neovim with the plugin on 'runtimepath' and no
---  more: no adapter registered, no setup() call and no duet module loaded (`config` and
---  `agent_env` are not used). `E.claude_on_path` gives such a child an agent to run.
---@field exec_wait? boolean false: the child's jobstart() does not wait until the job has run
---  exec (see EXEC_WAIT), for cases that stop an agent before that (default true)

---Create a child Neovim for e2e cases. `E.start(child)` (re)starts it; `E.new_set` does that
---before each case.
---@param opts? duet.e2e.ChildOpts
---@return table child MiniTest child Neovim
function E.new_child(opts)
  opts = opts or {}
  local env = vim.tbl_extend("force", { DUET_LOG_LEVEL = "debug" }, opts.env or {})
  local child = h.new_child(env)
  child.e2e = opts
  return child
end

---Path of the fake agent's record file: every byte the agent has read.
---@param child table
---@return string
---@param name? string the agent's own files (see `codex` in duet.e2e.ChildOpts), default the main agent's
function E.record_path(child, name)
  return child.home .. "/fake_agent" .. (name and ("." .. name) or "") .. ".record"
end

---Path of the fake agent's prompts file (the Claude-like, Codex-like and opencode-like modes): a JSON string per prompt it took in.
---@param child table
---@return string
---@param name? string the agent's own files (see `codex` in duet.e2e.ChildOpts), default the main agent's
function E.prompts_path(child, name)
  return child.home .. "/fake_agent" .. (name and ("." .. name) or "") .. ".prompts"
end

---Path of the fake agent's info file: its arguments, environment, cwd, pid and terminal size
---(FAKE_AGENT_INFO, see its script).
---@param child table
---@return string
---@param name? string the agent's own files (see `codex` in duet.e2e.ChildOpts), default the main agent's
function E.info_path(child, name)
  return child.home .. "/fake_agent" .. (name and ("." .. name) or "") .. ".info"
end

---Path of the fake agent's events file: a line per event (see its script).
---@param child table
---@return string
---@param name? string the agent's own files (see `codex` in duet.e2e.ChildOpts), default the main agent's
function E.events_path(child, name)
  return child.home .. "/fake_agent" .. (name and ("." .. name) or "") .. ".events"
end

-- Runs in the child: make jobstart() return only once the job's process has run exec.
--
-- Neovim forks a job's process with Neovim's own signal handlers and resets them a few
-- system calls later, before exec. A hangup in that window, e.g. from a jobstop() right
-- after the jobstart(), runs libuv's handler in the forked process, which writes into the
-- signal pipe it shares with Neovim: Neovim then reads a SIGHUP of its own and exits
-- ("Caught deadly signal 'SIGHUP'"). coder/claudecode.nvim found this race in its tests
-- (tests/helpers/termopen_wait.lua there), on loaded Linux runners. Real use is not
-- affected the same way: nobody stops an agent microseconds after starting it, and duet's
-- own stops wait for exec (lua/duet/terminal/exec.lua); a case's other jobs and wipes do not.
--
-- Until exec, the process's command line is the child's own; it changes at exec (the
-- fake agent runs `nvim --clean -l …`, never the child's command line). It is read from
-- /proc where there is one, else with ps. Both are read without running the event loop,
-- so no callback of the job (e.g. its on_exit) runs inside jobstart().
local EXEC_WAIT = [[
  local timeout_ms = ...
  local real = vim.fn.jobstart
  local has_proc = vim.uv.fs_stat("/proc/self/cmdline") ~= nil

  local function read(path)
    local file = io.open(path, "rb")
    if not file then
      return nil
    end
    local text = file:read("*a")
    file:close()
    return text
  end

  -- The command line of `pid`; nil once the process is gone or a zombie.
  local function cmdline(pid)
    if has_proc then
      local text = read("/proc/" .. pid .. "/cmdline")
      if text == "" then
        -- Inside exec, or a zombie.
        local stat = read("/proc/" .. pid .. "/stat") or ""
        if stat == "" or stat:match("^%d+ %b() (%a)") == "Z" then
          return nil
        end
      end
      return text
    end
    local ps = io.popen("ps -ww -o args= -p " .. pid .. " 2>/dev/null")
    if not ps then
      return nil
    end
    local text = vim.trim(ps:read("*a") or "")
    ps:close()
    return text ~= "" and text or nil
  end

  local own = cmdline(vim.fn.getpid())
  -- Counts, for a case to check the wait ran: jobs waited for, of those seen before exec,
  -- and waits that timed out.
  _G.exec_wait = { jobs = 0, forked = 0, timeouts = 0 }

  vim.fn.jobstart = function(...)
    local job = real(...)
    local ok, pid = pcall(vim.fn.jobpid, job)
    if own and ok and pid > 0 then
      _G.exec_wait.jobs = _G.exec_wait.jobs + 1
      local forked = false
      local deadline = vim.uv.hrtime() + timeout_ms * 1e6
      while true do
        local now = cmdline(pid)
        if now == nil or (now ~= own and now ~= "") then
          break
        elseif not forked then
          forked = true
          _G.exec_wait.forked = _G.exec_wait.forked + 1
        end
        if vim.uv.hrtime() > deadline then
          _G.exec_wait.timeouts = _G.exec_wait.timeouts + 1
          break
        end
        vim.uv.sleep(1) -- wait-ok: polls the job's process; the loop must not run here
      end
    end
    return job
  end
]]

---(Re)start the child in a fresh isolated environment, in an empty project directory
---(`child.project`, its cwd), give it a fixed screen size, register the fake agent and set
---duet up. With `claude`, no adapter is registered: the real Claude adapter runs the fake
---agent in its Claude-like mode (the adapter's flags after the script are left in its `arg`).
---With `bare`, it stops before that: no adapter is registered and setup() is not called, so
---no duet module is loaded. The child's jobstart() waits until the job has run exec
---(see EXEC_WAIT above), so a case can stop an agent right after starting it; with
---`exec_wait = false` it does not, for a case about that race itself.
---@param child table made by `E.new_child`
function E.start(child)
  local opts = child.e2e or {}
  child.setup()
  -- Where duet.log goes, asked now: a dump may find the child gone, and stdpath("log")
  -- differs across Neovim versions.
  child.log_dir = child.fn.stdpath("log")
  if opts.exec_wait ~= false then
    child.lua(EXEC_WAIT, { h.timeout(E.TIMEOUT) })
  end
  -- The project the case works in, so the agent and duet never touch this repo.
  child.project = child.home .. "/project"
  vim.fn.mkdir(child.project, "p")
  child.fn.chdir(child.project)
  child.o.columns = E.COLUMNS
  child.o.lines = E.LINES
  if opts.bare then
    return
  end
  E.setup_agent(child)
end

---Register the set's agent and set duet up, as `E.start` does for a child that is not `bare`:
---the fake agent (or, with `claude`, `codex` or `opencode`, the real adapters running it), with the set's
---`agent_env` and `config`. For a `bare` child once a case has made duet loadable its own way
---(e.g. a LuaRocks layout).
---@param child table made by `E.new_child`, started
function E.setup_agent(child)
  local opts = child.e2e or {}
  local agent_env = vim.tbl_extend("force", {
    FAKE_AGENT_RECORD = E.record_path(child),
    FAKE_AGENT_EVENTS = E.events_path(child),
    FAKE_AGENT_INFO = E.info_path(child),
  }, opts.agent_env or {})
  if opts.claude or opts.codex or opts.opencode then
    -- The real adapters, each running the fake agent in its mode. Beside Claude, Codex's
    -- fake agent has files of its own.
    local envs, agent = {}, opts.claude and "claude" or opts.codex and "codex" or "opencode"
    if opts.opencode then
      envs.opencode = vim.tbl_extend("force", agent_env, {
        FAKE_AGENT_MODE = "opencode",
        FAKE_AGENT_PROMPTS = E.prompts_path(child),
        -- `--version`, which duet asks before the session starts, prints opencode v1's.
        FAKE_AGENT_VERSION_LINE = "1.19.6",
      }, opts.agent_env or {})
    end
    if opts.claude then
      -- The set's agent_env wins over the default paths, as for the generic fake.
      envs.claude = vim.tbl_extend("force", agent_env, {
        FAKE_AGENT_MODE = "claude",
        FAKE_AGENT_PROMPTS = E.prompts_path(child),
      }, opts.agent_env or {})
    end
    if opts.codex then
      local name = opts.claude and "codex" or nil
      envs.codex = vim.tbl_extend("force", agent_env, {
        FAKE_AGENT_MODE = "codex",
        FAKE_AGENT_RECORD = E.record_path(child, name),
        FAKE_AGENT_EVENTS = E.events_path(child, name),
        FAKE_AGENT_INFO = E.info_path(child, name),
        FAKE_AGENT_PROMPTS = E.prompts_path(child, name),
      }, opts.agent_env or {})
    end
    child.lua(
      [[
      local script, agent, envs, config = ...
      local agents = {}
      for name, env in pairs(envs) do
        agents[name] = { cmd = { vim.v.progpath, "--clean", "-l", script }, env = env }
      end
      require("duet").setup(vim.tbl_deep_extend("force", { agent = agent, agents = agents }, config))
    ]],
      { E.FAKE_AGENT, agent, envs, opts.config or vim.empty_dict() }
    )
    return
  end
  child.lua(
    [[
    local script, agent_env, config = ...
    -- The prompt is the last thing the agent draws: its input box is the last row that
    -- starts with it, and the rows below, where a long input wraps.
    local function input_box(lines)
      for i = #lines, 1, -1 do
        if vim.startswith(lines[i], "fake>") then
          return table.concat(lines, "", i)
        end
      end
      return nil
    end
    h.fake_agent({
      name = "fake",
      cmd = { vim.v.progpath, "--clean", "-l", script },
      env = agent_env,
      -- Ready while the input box is on screen.
      read_screen = function(_, lines)
        local box = input_box(lines)
        return { ready = box ~= nil, input = box and box:match("^fake> ?(.*)$") or nil }
      end,
    })
    require("duet").setup(vim.tbl_deep_extend("force", { agent = "fake" }, config))
  ]],
    { E.FAKE_AGENT, agent_env, opts.config or vim.empty_dict() }
  )
end

---Put a `claude` command on the child's PATH, as a user who installed Claude Code has one:
---`<child.home>/bin/claude`, a shell script that answers `--version` with
---`E.CLAUDE_VERSION`, `auth status` with `E.CLAUDE_AUTH_STATUS` and otherwise runs the fake agent in its Claude-like mode with its
---arguments. The child's environment gets the fake agent's record, events, info and prompts
---files and FAKE_AGENT_MODE=claude, so the agent inherits them the way it inherits the
---user's shell environment, and so does every agent the child starts afterwards: use it with
---`bare` or `claude`, not with the generic fake. Loads no duet module, so it suits a `bare`
---child. Call it again after each start: the child's directory is new.
---@param child table
---@return string path the script
function E.claude_on_path(child)
  local bin = child.home .. "/bin"
  vim.fn.mkdir(bin, "p")
  local path = bin .. "/claude"
  local progpath = child.lua_get("vim.v.progpath")
  -- Quoted for sh by hand: shellescape() follows 'shell', which may be csh or fish.
  local function quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end
  local script = {
    "#!/bin/sh",
    'if [ "$1" = "--version" ]; then',
    "  echo " .. quote(E.CLAUDE_VERSION),
    "  exit 0",
    "fi",
    'if [ "$1" = "auth" ] && [ "$2" = "status" ]; then',
    "  echo " .. quote(E.CLAUDE_AUTH_STATUS),
    "  exit 0",
    "fi",
    ('exec %s --clean -l %s "$@"'):format(quote(progpath), quote(E.FAKE_AGENT)),
  }
  vim.fn.writefile(script, path)
  vim.uv.fs_chmod(path, tonumber("755", 8))
  child.lua(
    [[
    local bin, env = ...
    vim.env.PATH = bin .. ":" .. vim.env.PATH
    for key, value in pairs(env) do
      vim.env[key] = value
    end
  ]],
    {
      bin,
      {
        FAKE_AGENT_MODE = "claude",
        FAKE_AGENT_RECORD = E.record_path(child),
        FAKE_AGENT_EVENTS = E.events_path(child),
        FAKE_AGENT_INFO = E.info_path(child),
        FAKE_AGENT_PROMPTS = E.prompts_path(child),
      },
    }
  )
  return path
end

---Run an Ex command in the child, as typed on the command line. A Vim error fails the case;
---duet's own errors are notifications (see `E.notes`).
---@param child table
---@param ex string e.g. "Duet send hello"
function E.cmd(child, ex)
  child.cmd(ex)
end

---Type keys in the child (see MiniTest child.type_keys).
---@param child table
---@param ... string|string[]
function E.type(child, ...)
  child.type_keys(...)
end

---Click at `needle` in the terminal of the current duet session (see `h.click`).
---@param child table
---@param needle string
---@param key? string default "<C-LeftMouse>"
---@param offset? integer cells after the start of `needle`
---@param rest? string keys sent after the press at the same place, one event each, e.g.
---  "<C-LeftRelease> <C-LeftMouse> <C-LeftRelease>" for a double click
function E.click(child, needle, key, offset, rest)
  child.lua("_G.s = require('duet.terminal').current() or require('duet.terminal').list()[1]")
  h.click(child, needle, key, offset, rest)
end

---Click with `key` at a screen cell, 1-based as `screenpos()` and `win_screenpos()` give it:
---anywhere on the screen, such as another window or a status line. Unlike `E.click`, it
---does not wait for the place to show anything first.
---@param child table
---@param row integer
---@param col integer
---@param key? string default "<C-LeftMouse>"
function E.click_at(child, row, col, key)
  child.api.nvim_input(("%s<%d,%d>"):format(key or "<C-LeftMouse>", col - 1, row - 1))
end

---The screen cell (1-based `{ row, col }`) of the first character of `text` on the last line of
---the current review's panel that has it; nil when no line has it or the panel is not shown.
---@param child table
---@param text string
---@return integer[]|nil
function E.panel_cell(child, text)
  local cell = child.lua(
    [[
    local text = ...
    local view = require("duet.review.ui").current()
    local win = view and view:panel_window()
    if not win then
      return vim.NIL
    end
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
    for i = #lines, 1, -1 do
      local at = lines[i]:find(text, 1, true)
      if at then
        local pos = vim.fn.screenpos(win, i, at)
        return { pos.row, pos.col }
      end
    end
    return vim.NIL
  ]],
    { text }
  )
  return cell ~= vim.NIL and cell or nil
end

---Click with the left button on `text` in the current review's panel (see `E.panel_cell`): a
---press and a release there; with `to`, a drag: the press on `text`, then the mouse dragged to
---`to` and released there. A cell (`{ row, col }`) in place of a text clicks there.
---@param child table
---@param text string|integer[]
---@param to? string|integer[]
function E.click_panel(child, text, to)
  local from = E.panel_target(child, text)
  E.click_at(child, from[1], from[2], "<LeftMouse>")
  local last = from
  if to then
    last = E.panel_target(child, to)
    E.click_at(child, last[1], last[2], "<LeftDrag>")
  end
  E.click_at(child, last[1], last[2], "<LeftRelease>")
end

---The screen cell of `text` in the current review's panel (see `E.panel_cell`), failing when no
---line has it; a cell (`{ row, col }`) as is.
---@param child table
---@param where string|integer[]
---@return integer[]
function E.panel_target(child, where)
  if type(where) == "table" then
    return where
  end
  return assert(E.panel_cell(child, where), ("%q is not in the review's panel"):format(where))
end

---Click `count` times (2: a double click) with the left button on `text` in the current review's
---panel (see `E.panel_target`): the presses and releases in one input, with nothing between them
---(no probe, as `E.click` sends, which would reset Neovim's click count), so Neovim reads
---`<2-LeftMouse>`, `<3-LeftMouse>`, … from the second press on.
---@param child table
---@param text string|integer[]
---@param count integer
function E.multi_click_panel(child, text, count)
  local at = E.panel_target(child, text)
  local cell = ("<%d,%d>"):format(at[2] - 1, at[1] - 1)
  child.api.nvim_input(("<LeftMouse>%s<LeftRelease>%s"):format(cell, cell):rep(count))
end

-- Runs in the child: the buffer of the current duet session, else of the latest one.
local SESSION_BUF = [[
  local t = require("duet.terminal")
  local s = t.current() or t.list()[1]
  local buf = s and s.buf
]]

---@class duet.e2e.Session
---@field id string
---@field agent string the agent's name
---@field root string
---@field buf integer
---@field job? integer nil once the agent has exited
---@field exit_code? integer set once it has
---@field run_dir string
---@field visible boolean shown in the current tab
---@field window? integer its window in the current tab
---@field conversation_id? string the agent's conversation id, once a payload of its hook `status` gave one
---@field read_at? integer the loop time (vim.uv.now()) of the last read of its screen

---The current duet session (`require("duet.terminal").current()`, else the latest one) as
---data, or nil without one.
---@param child table
---@return duet.e2e.Session|nil
function E.session(child)
  local session = child.lua(SESSION_BUF .. [[
    if not s then
      return vim.NIL
    end
    return {
      id = s.id,
      agent = s.agent.name,
      root = s.root,
      buf = s.buf,
      job = s.job,
      exit_code = s.exit_code,
      run_dir = s.run_dir,
      visible = s:is_visible(),
      window = s:window(),
      conversation_id = s.conversation_id,
      read_at = s.read_at,
    }
  ]])
  if session == vim.NIL then
    return nil
  end
  return session
end

---Lines of the current duet session's terminal buffer; {} without a session.
---@param child table
---@return string[]
function E.terminal_lines(child)
  return child.lua(SESSION_BUF .. [[
    if not (buf and vim.api.nvim_buf_is_valid(buf)) then
      return {}
    end
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  ]])
end

---The child's screen as text, one string per row.
---@param child table
---@return string[]
function E.screen_lines(child)
  local rows = {}
  for i, row in ipairs(child.get_screenshot().text) do
    rows[i] = table.concat(row)
  end
  return rows
end

---Wait until `fn` returns true, polling it from the runner, for at most `ms` (scaled).
---@param fn fun(): boolean
---@param ms? integer default `E.TIMEOUT`
---@return boolean
local function poll(fn, ms)
  return (h.wait(fn, ms or E.TIMEOUT))
end

---Wait until the current duet session's terminal (lines joined, so wrapped text counts)
---shows `needle`. Fails the case with the terminal's text if it doesn't in time.
---@param child table
---@param needle string
---@param ms? integer default `E.TIMEOUT`, scaled
function E.wait_for_terminal(child, needle, ms)
  local text = ""
  local found = poll(function()
    text = table.concat(E.terminal_lines(child), "")
    return text:find(needle, 1, true) ~= nil
  end, ms)
  if not found then
    error(("terminal does not show %q:\n%s"):format(needle, table.concat(E.terminal_lines(child), "\n")), 2)
  end
end

---Wait until the child's screen shows `needle` on one row. Fails the case with the screen
---if it doesn't in time.
---@param child table
---@param needle string
---@param ms? integer default `E.TIMEOUT`, scaled
function E.wait_for_screen(child, needle, ms)
  local found = poll(function()
    for _, row in ipairs(E.screen_lines(child)) do
      if row:find(needle, 1, true) then
        return true
      end
    end
    return false
  end, ms)
  if not found then
    error(("screen does not show %q:\n%s"):format(needle, tostring(child.get_screenshot())), 2)
  end
end

---@class duet.e2e.Window
---@field buftype string
---@field filetype string
---@field duet boolean the buffer is a duet session's terminal
---@field current boolean
---@field float boolean
---@field width integer
---@field height integer

---The current tab's window layout: `vim.fn.winlayout()` with each window id replaced by a
---`duet.e2e.Window`, e.g. `{ "row", { { "leaf", <code window> }, { "leaf", <terminal> } } }`.
---Floating windows are listed in `floats`.
---@param child table
---@return { layout: table, floats: duet.e2e.Window[] }
function E.layout(child)
  return child.lua([[
    local function info(win)
      local buf = vim.api.nvim_win_get_buf(win)
      return {
        buftype = vim.bo[buf].buftype,
        filetype = vim.bo[buf].filetype,
        duet = vim.b[buf].duet_session ~= nil,
        current = win == vim.api.nvim_get_current_win(),
        float = vim.api.nvim_win_get_config(win).relative ~= "",
        width = vim.api.nvim_win_get_width(win),
        height = vim.api.nvim_win_get_height(win),
      }
    end
    local function walk(node)
      if node[1] == "leaf" then
        return { "leaf", info(node[2]) }
      end
      local kids = {}
      for i, kid in ipairs(node[2]) do
        kids[i] = walk(kid)
      end
      return { node[1], kids }
    end
    local floats = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        floats[#floats + 1] = info(win)
      end
    end
    return { layout = walk(vim.fn.winlayout()), floats = floats }
  ]])
end

---Whether the current review of the child shows a file or an explanation's page (the overview's,
---in place of a file, #777), its files listed.
---@param child table
---@return boolean
function E.review_shows(child)
  return child.lua([[
    local view = require("duet.review.ui").current()
    return view ~= nil and view.files ~= nil and (view.shown ~= nil or view:page_shown())
  ]])
end

---Whether the child's current window is an explanation's page (the overview's has the focus once
---the explanation opens).
---@param child table
---@return boolean
function E.in_page(child)
  return child.lua("return vim.api.nvim_buf_get_name(0):find('duet://explain-page', 1, true) ~= nil")
end

---Move the focus out of an explanation's page to the review's top-left window (`<C-w>t`: the
---panel, where the page the explanation opens with came from), the page left open; nothing when
---the focus is not in a page.
---@param child table
function E.leave_page(child)
  if E.in_page(child) then
    E.cmd(child, "wincmd t")
  end
end

---Show the review's first file in place of the overview's page an explanation opens with
---(#777), as a user does: <Tab> on the panel; the focus left in the panel. Nothing more when the
---review shows a file already.
---@param child table
function E.show_first_file(child)
  E.leave_page(child)
  if child.lua("return require('duet.review.ui').current().shown ~= nil") then
    return
  end
  E.cmd(child, "wincmd t")
  E.type(child, "<Tab>")
  if
    not h.wait(function()
      return child.lua("return require('duet.review.ui').current().shown ~= nil")
    end, E.TIMEOUT)
  then
    error("the review shows no file", 2)
  end
end

---The window of the review's diff area (its new window, not a float) that shows an explanation's
---page in the child's current tab (#777), nil without one.
---@param child table
---@return integer|nil
function E.page_window(child)
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    local win = view and view:windows().new
    if win and vim.api.nvim_win_get_config(win).relative == "" then
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("duet://explain-page", 1, true) then
        return win
      end
    end
    return vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---The lines an explanation's page in the child's current tab shows (#745), in the review's diff
---area (E.page_window()): its buffer's lines but the fence lines its markdown hides; nil without
---a page there.
---@param child table
---@return string[]|nil
function E.page_lines(child)
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    local new = view and view:windows().new
    for _, win in ipairs(new and vim.api.nvim_win_get_config(new).relative == "" and { new } or {}) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.api.nvim_buf_get_name(buf):find("duet://explain-page", 1, true) then
        local hides = vim.wo[win].conceallevel > 0
        local out = {}
        for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
          if not (hides and line:find("^%s*[`~][`~][`~]")) then
            out[#out + 1] = line
          end
        end
        return out
      end
    end
    return vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---Notifications the child has shown, oldest first.
---@param child table
---@return { msg: string, level: integer }[]
function E.notes(child)
  return child.lua_get("_G.notes")
end

---Every byte the fake agent has read so far ("" before it read any).
---@param child table
---@param name? string the agent whose record (see `E.record_path`)
---@return string
function E.record(child, name)
  local file = io.open(E.record_path(child, name), "rb")
  if not file then
    return ""
  end
  local data = file:read("*a")
  file:close()
  return data
end

---The prompts the fake agent (Claude-like mode) has taken in so far, oldest first.
---@param child table
---@param name? string the agent whose prompts (see `E.prompts_path`)
---@return string[]
function E.prompts(child, name)
  local file = io.open(E.prompts_path(child, name), "rb")
  if not file then
    return {}
  end
  local text = file:read("*a")
  file:close()
  -- Only whole lines: the agent may be writing the last one.
  local prompts = {}
  for line in text:gmatch("([^\n]*)\n") do
    prompts[#prompts + 1] = vim.json.decode(line)
  end
  return prompts
end

---Wait until the fake agent (Claude-like mode) has taken in `n` prompts. Fails the case with
---its prompts if it doesn't in time.
---@param child table
---@param n integer
---@param ms? integer default `E.TIMEOUT`, scaled
---@param name? string the agent whose prompts (see `E.prompts_path`)
---@return string[] prompts
function E.wait_for_prompts(child, n, ms, name)
  if not poll(function()
    return #E.prompts(child, name) >= n
  end, ms) then
    local prompts = E.prompts(child, name)
    error(("the agent took in %d prompts, not %d: %s"):format(#prompts, n, vim.inspect(prompts)), 2)
  end
  return E.prompts(child, name)
end

---What the adapter reads in the current duet session's input box now (see
---`duet.Session:input`): nil without a session or an input box on screen.
---@param child table
---@return string|nil
function E.input_box(child)
  local box = child.lua(SESSION_BUF .. [[
    return s and s:input()
  ]])
  if box == vim.NIL then
    return nil
  end
  return box
end

---The fake agent's events so far, oldest first (see its script).
---@param child table
---@param name? string the agent whose events (see `E.events_path`)
---@return string[]
function E.events(child, name)
  local file = io.open(E.events_path(child, name), "rb")
  if not file then
    return {}
  end
  local text = file:read("*a")
  file:close()
  return vim.split(text, "\n", { trimempty = true })
end

---Wait until the fake agent has had `event` `count` times (default 1). Fails the case with
---its events if it doesn't in time.
---@param child table
---@param event string
---@param count? integer
---@param ms? integer default `E.TIMEOUT`, scaled
---@param name? string the agent whose events (see `E.events_path`)
function E.wait_for_event(child, event, count, ms, name)
  local function seen()
    return #vim.tbl_filter(function(e)
      return e == event
    end, E.events(child, name))
  end
  if not poll(function()
    return seen() >= (count or 1)
  end, ms) then
    local events = vim.inspect(E.events(child, name))
    error(("the agent had %q %d times, not %d: %s"):format(event, seen(), count or 1, events), 2)
  end
end

---@class duet.e2e.AgentInfo
---@field args string[] the fake agent script's arguments
---@field env table<string, string> its environment
---@field cwd string
---@field pid integer
---@field rows integer its terminal's size when it started
---@field columns integer

---What the latest fake agent wrote in its info file (see `E.info_path`), or nil before one did.
---@param child table
---@param name? string the agent whose info (see `E.info_path`)
---@return duet.e2e.AgentInfo|nil
function E.agent_info(child, name)
  local file = io.open(E.info_path(child, name), "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  local ok, info = pcall(vim.json.decode, text)
  return ok and info or nil
end

---The pid of the current duet session's running job (see `E.session`), or nil.
---@param child table
---@return integer|nil
local function session_pid(child)
  local pid = child.lua(SESSION_BUF .. [[
    local ok, pid = pcall(vim.fn.jobpid, s and s.job or -1)
    return ok and pid or vim.NIL
  ]])
  return pid ~= vim.NIL and pid or nil
end

---Wait until the fake agent's info (see `E.agent_info`) passes `check` (default: it is the
---current session's agent's, by its pid, not one left by an earlier agent). Fails the case
---with the info if it doesn't in time.
---@param child table
---@param check? fun(info: duet.e2e.AgentInfo): boolean
---@param ms? integer default `E.TIMEOUT`, scaled
---@param name? string the agent whose info (see `E.info_path`)
---@return duet.e2e.AgentInfo info
function E.wait_for_info(child, check, ms, name)
  check = check or function(i)
    return i.pid == session_pid(child)
  end
  local info
  if not poll(function()
    info = E.agent_info(child, name)
    return info ~= nil and check(info)
  end, ms) then
    local shown = info and vim.inspect(vim.tbl_extend("force", info, { env = "..." })) or "none"
    error("the agent's info does not pass the check: " .. shown, 2)
  end
  return info
end

---The child's mode now, as `nvim_get_mode().mode` gives it (e.g. "t" in Terminal mode, "nt"
---in Normal mode in a terminal).
---@param child table
---@return string
function E.mode(child)
  return child.api.nvim_get_mode().mode
end

---Wait until the child is in `mode` (see `E.mode`). Fails the case with the mode it is in if
---it isn't in time: a mode change lands once the child runs its event loop.
---@param child table
---@param mode string
---@param ms? integer default `E.TIMEOUT`, scaled
function E.wait_for_mode(child, mode, ms)
  if not poll(function()
    return E.mode(child) == mode
  end, ms) then
    error(("the mode is %q, not %q"):format(E.mode(child), mode), 2)
  end
end

---Leave Terminal mode in the agent's terminal with `<C-\\><C-n>`, as the user does, and wait
---until the mode is "nt".
---@param child table
function E.normal_mode(child)
  E.type(child, [[<C-\><C-n>]])
  E.wait_for_mode(child, "nt")
end

---Write a file at `rel` under the child's project directory (its directories created).
---@param child table
---@param rel string
---@param lines string[]
---@return string path absolute
function E.write_file(child, rel, lines)
  local path = vim.fs.joinpath(child.project, rel)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
  return path
end

---Write a file at `rel` under the child's project with `lines` (`E.write_file`) and open it
---in the current window with `:edit`, as the user does.
---@param child table
---@param rel string
---@param lines string[]
---@return string path absolute
function E.edit(child, rel, lines)
  local path = E.write_file(child, rel, lines)
  -- Relative to the child's cwd when under it, as the user types it; else absolute.
  E.cmd(child, "edit " .. vim.fn.fnameescape(child.fn.fnamemodify(path, ":.")))
  return path
end

---The lines of the buffer of the file `rel` under the child's project; {} without one.
---@param child table
---@param rel string
---@return string[]
function E.buffer_lines(child, rel)
  return child.lua(
    [[
    local buf = vim.fn.bufnr(...)
    return buf == -1 and {} or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  ]],
    { vim.fs.joinpath(child.project, rel) }
  )
end

---Wait until the buffer of the file `rel` under the child's project holds `lines`. Fails
---the case with what it holds if it doesn't in time.
---@param child table
---@param rel string
---@param lines string[]
---@param ms? integer default `E.TIMEOUT`, scaled
function E.wait_for_buffer(child, rel, lines, ms)
  if not poll(function()
    return vim.deep_equal(E.buffer_lines(child, rel), lines)
  end, ms) then
    error(("buffer %s holds %s, not %s"):format(rel, vim.inspect(E.buffer_lines(child, rel)), vim.inspect(lines)), 2)
  end
end

---Move the cursor in the current window to the first `needle` after it, as the user does:
---a typed `/\V<needle><CR>` (Normal mode; the search wraps around the end). Fails the case
---when the cursor is not on `needle` then.
---@param child table
---@param needle string plain text
function E.search(child, needle)
  local pattern = needle:gsub("\\", "\\\\"):gsub("/", "\\/"):gsub("<", "<lt>")
  child.type_keys("/\\V" .. pattern .. "<CR>")
  local at = child.lua(
    [[
    local line, col = vim.api.nvim_get_current_line(), vim.fn.col(".")
    return line:sub(col, col + #... - 1) == ... or line
  ]],
    { needle }
  )
  if at ~= true then
    error(("the cursor is not on %q: %q"):format(needle, at), 2)
  end
end

---@class duet.e2e.Where
---@field name string the current buffer's name (absolute for a file)
---@field line integer the cursor's line
---@field col integer its 1-based byte column
---@field terminal boolean the buffer is a terminal
---@field win integer the current window

---Where the user is: the current window, its buffer and the cursor.
---@param child table
---@return duet.e2e.Where
function E.where(child)
  return child.lua([[
    return {
      name = vim.api.nvim_buf_get_name(0),
      line = vim.fn.line("."),
      col = vim.fn.col("."),
      terminal = vim.bo.buftype == "terminal",
      win = vim.api.nvim_get_current_win(),
    }
  ]])
end

---Make a git repository at `rel` under the child's project directory (created), so it goes
---away with the case's directory.
---@param child table
---@param rel string
---@return string root absolute
function E.git_repo(child, rel)
  local root = vim.fs.joinpath(child.project, rel)
  vim.fn.mkdir(root, "p")
  h.git(root, "init", "-q")
  return root
end

---Whether the process `pid` is still there (a zombie counts until it is reaped).
---@param pid integer
---@return boolean
function E.process_alive(pid)
  return vim.uv.kill(pid, 0) == 0
end

---Wait until the child Neovim has exited. Make it exit with keys sent by
---`child.api.nvim_input()`: `E.type` and `E.cmd` wait for an answer the child, gone, never
---gives.
---@param child table
---@param ms? integer default `E.TIMEOUT`, scaled
---@return boolean exited
---@return integer|nil code its exit code, when this process still knows it
function E.wait_for_exit(child, ms)
  local code = vim.fn.jobwait({ child.job.id }, h.timeout(ms or E.TIMEOUT))[1]
  -- -3: the job is gone already, so it has exited; -1: the timeout.
  if code == -3 then
    return true, nil
  end
  return code >= 0, code >= 0 and code or nil
end

---Whether job `job` of the child (e.g. a session's `job`) is still running as duet's job. False
---as soon as the job is stopped (`jobstop`), even if its process has not exited yet: to see the
---process go, wait for `not E.process_alive(pid)`.
---@param child table
---@param job integer
---@return boolean
function E.job_running(child, job)
  return child.lua_get("vim.fn.jobwait({ ... }, 0)[1] == -1", { job })
end

---Wait until the current session's agent has exited and duet has handled the exit: that
---session has an `exit_code`, or is gone (closed on exit). Fails the case if there is no
---current session at the start, or if it does not exit in time.
---@param child table
---@param ms? integer default `E.TIMEOUT`, scaled
function E.wait_for_agent_exit(child, ms)
  local start = E.session(child)
  if not start then
    error("no current session to wait for", 2)
  end
  local found
  if
    not poll(function()
      found = child.lua(
        [[
        for _, s in ipairs(require("duet.terminal").list()) do
          if s.id == ... then
            return { id = s.id, job = s.job, exit_code = s.exit_code }
          end
        end
        return vim.NIL
      ]],
        { start.id }
      )
      return found == vim.NIL or found.exit_code ~= nil
    end, ms)
  then
    error("the agent has not exited: " .. vim.inspect(found), 2)
  end
end

---Set duet up again with `config` over `{ agent = "fake" }` (setup() starts from the
---defaults, so the options of `E.new_set` are dropped). The fake agent's environment can be
---set per case there: `{ agents = { fake = { env = { FAKE_AGENT_PRINT = "a.lua:1" } } } }`.
---@param child table
---@param config table
function E.setup(child, config)
  child.lua("require('duet').setup(...)", { vim.tbl_deep_extend("force", { agent = "fake" }, config) })
end

---Set duet up with `config` (see `E.setup`) and the fake agent printing `text` at start, open
---the agent with `:Duet` and wait until it is ready, in Terminal mode (`terminal.auto_insert`).
---@param child table
---@param text string
---@param config? table
function E.open_agent(child, text, config)
  E.setup(
    child,
    vim.tbl_deep_extend("force", { agents = { fake = { env = { FAKE_AGENT_PRINT = text } } } }, config or {})
  )
  E.cmd(child, "Duet")
  E.wait_for_event(child, "ready")
  E.wait_for_terminal(child, "fake>")
  E.wait_for_mode(child, "t")
end

---Open the agent of a `{ claude = true }` set with `:Duet` and wait until the Claude-like
---fake shows its input box.
---@param child table
---@param ready? integer how many agents have been ready by then (default 1)
function E.open_claude(child, ready)
  E.cmd(child, "Duet")
  E.wait_for_event(child, "ready", ready)
  E.wait_for_terminal(child, "⏵⏵ auto mode on")
end

---Open the agent of a `{ codex = true }` set with `:Duet` (`:Duet open codex` beside Claude)
---and wait until the Codex-like fake shows its composer.
---@param child table
---@param name? string the agent's files (see `E.events_path`): "codex" beside Claude
function E.open_codex(child, name)
  E.cmd(child, name and "Duet open codex" or "Duet")
  E.wait_for_event(child, "ready", 1, nil, name)
  E.wait_for_terminal(child, "? for shortcuts")
end

---Wait until duet's watcher of the directory `rel` of the project reports changes. macOS
---starts the watching of a directory (FSEvents) on another thread, so a change right after
---a watch starts can go unseen; a real agent writes long after the buffer is opened. A file
---no buffer shows is written there until duet has it pending, then the check of it is
---waited for. Neovim's own watching (0.13+) watches files, with no such delay.
---@param child table
---@param rel? string a directory relative to the project (default ".", the project)
function E.wait_watching(child, rel)
  rel = rel or "."
  if child.lua_get("require('duet.watch').native()") then
    return
  end
  local eq = MiniTest.expect.equality
  local dir = vim.fs.normalize(vim.fs.joinpath(child.project, rel))
  local probe = vim.fs.joinpath(dir, ".probe")
  local n = 0
  local function pending()
    return vim.tbl_contains(child.lua_get("require('duet.watch').pending_dirs()"), dir)
  end
  -- Only the probe may make the directory pending: a check from elsewhere (e.g. leaving the
  -- terminal) is waited out first.
  eq(
    h.wait(function()
      return not pending()
    end, E.TIMEOUT),
    true
  )
  local seen = h.wait(function()
    n = n + 1
    vim.fn.writefile({ tostring(n) }, probe)
    return pending()
  end, E.TIMEOUT)
  eq({ "watching " .. rel, seen }, { "watching " .. rel, true })
  eq(
    h.wait(function()
      return not pending()
    end, E.TIMEOUT),
    true
  )
end

---`n` lines `line 1` … `line <n>`, for a file whose lines are easy to tell apart.
---@param n integer
---@return string[]
function E.numbered(n)
  return vim.tbl_map(function(i)
    return "line " .. i
  end, vim.fn.range(1, n))
end

---Set duet up again with `terminal` options and the fake agent as `agent` (setup() starts
---from the defaults, so the options of `E.new_set` are dropped).
---@param child table
---@param terminal table
function E.setup_terminal(child, terminal)
  E.setup(child, { terminal = terminal })
end

---The bridge's script, absolute.
E.BRIDGE = vim.fn.fnamemodify("bridge/mcp.lua", ":p")

---@type duet.e2e.Bridge[]
local bridges = {}

-- The TUI of `E.focus` attached to each child, until the case ends.
---@type table<table, { job: integer }>
local focus_uis = {}

---@class duet.e2e.BridgeOpts
---@field address? string the editor's socket, `NVIM` (default the child's `v:servername`)
---@field session? string `DUET_SESSION` (default "test-session")
---@field env? table<string, string> more environment, over the rest (`NVIM = ""` unsets it in effect)
---@field command? string[] the command that starts it (default `nvim -l bridge/mcp.lua`), e.g. the one
---  duet gave the agent

---@class duet.e2e.Bridge           -- a bridge process (bridge/mcp.lua) the case talks MCP to
---@field proc vim.SystemObj
---@field stdout string              -- what it wrote to stdout, as it came
---@field lines string[]             -- every line it wrote to stdout
---@field messages table[]           -- those lines decoded; a line that is not JSON is `{ raw = line }`
---@field stderr string
---@field code? integer              -- its exit code, once it exited
---@field exited_at? number          -- when it exited, `vim.uv.hrtime()`
local Bridge = {}
Bridge.__index = Bridge

---Start the bridge, `nvim -l bridge/mcp.lua`, with the child (or `opts.address`) as its editor,
---as an agent does. The case talks to it on its stdin and stdout; `E.new_set` kills it after the
---case if it still runs. Its log goes to the child's duet.log (same XDG dirs), so a failed
---case's artifacts have it.
---@param child? table the editor; may be nil with `opts.address`
---@param opts? duet.e2e.BridgeOpts
---@return duet.e2e.Bridge
function E.start_bridge(child, opts)
  opts = opts or {}
  local address = opts.address or assert(child, "start_bridge: no child, no opts.address").lua_get("vim.v.servername")
  local dir = child and child.home or h.short_tmp_dir()
  local env = vim.tbl_extend("force", h.isolated_env(dir), {
    DUET_LOG_LEVEL = "debug",
    NVIM = address,
    DUET_SESSION = opts.session or "test-session",
  }, opts.env or {})
  local bridge = setmetatable({ stdout = "", lines = {}, messages = {}, stderr = "" }, Bridge)
  local pending = ""
  bridge.proc = vim.system(opts.command or { vim.v.progpath, "-l", E.BRIDGE }, {
    stdin = true,
    env = env,
    stdout = function(_, data)
      local function add(line)
        table.insert(bridge.lines, line)
        local ok, msg = pcall(vim.json.decode, line)
        table.insert(bridge.messages, ok and type(msg) == "table" and msg or { raw = line })
      end
      if data == nil then
        -- EOF: output without a newline is a line too, for `assert_clean`.
        if pending ~= "" then
          add(pending)
          pending = ""
        end
        return
      end
      bridge.stdout = bridge.stdout .. data
      pending = pending .. data
      while pending:find("\n", 1, true) do
        local line, rest = pending:match("^([^\n]*)\n(.*)$")
        pending = rest
        add(line)
      end
    end,
    stderr = function(_, data)
      bridge.stderr = bridge.stderr .. (data or "")
    end,
  }, function(result)
    bridge.exited_at = vim.uv.hrtime()
    bridge.code = result.code
  end)
  table.insert(bridges, bridge)
  return bridge
end

---The hook bridge's script, absolute.
E.HOOK = vim.fn.fnamemodify("bridge/hook.lua", ":p")

---Run the hook bridge, `nvim -l bridge/hook.lua <name>`, as an agent runs a hook: with the
---child (or `opts.address`) as its editor, `input` written to its stdin, which is then closed.
---It is a `duet.e2e.Bridge` (`E.start_bridge`'s options): wait for it with `wait_exit()`, read
---`stdout` and `stderr`; `E.new_set` kills it after the case if it still runs.
---@param child? table the editor; may be nil with `opts.address`
---@param name? string the hook; nil runs it without one
---@param input? string the payload
---@param opts? duet.e2e.BridgeOpts `command` replaces the whole command, name included
---@return duet.e2e.Bridge
function E.start_hook(child, name, input, opts)
  local hook =
    E.start_bridge(child, vim.tbl_extend("force", { command = { vim.v.progpath, "-l", E.HOOK, name } }, opts or {}))
  if input then
    hook.proc:write(input)
  end
  hook:close_stdin()
  return hook
end

---The entry of `event` in the settings file that `:Duet` gave Claude Code (the Claude-like fake,
---`--settings`), and the agent's info: the first whose matcher is `filter.matcher` (any when nil)
---and whose command ends with duet's hook `filter.hook` (any when nil).
---@param child table
---@param event string
---@param filter? { matcher?: string, hook?: string }
---@return table entry
---@return table info
local function claude_hook_entry(child, event, filter)
  filter = filter or {}
  local info = E.wait_for_info(child)
  local at = vim.fn.index(info.args, "--settings")
  assert(at >= 0, "no --settings")
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(info.args[at + 2]), "\n")).hooks
  local entries = assert(hooks[event], "no hook of " .. event)
  for _, entry in ipairs(entries) do
    if
      (filter.matcher == nil or entry.matcher == filter.matcher)
      and (filter.hook == nil or vim.endswith(entry.hooks[1].command, " " .. filter.hook))
    then
      return entry, info
    end
  end
  error(
    ("no entry of %s with the matcher %s for the hook %s"):format(
      event,
      tostring(filter.matcher),
      tostring(filter.hook)
    ),
    2
  )
end

---Start the hook of `event` that `:Duet` gave Claude Code (the Claude-like fake) in its settings
---file (`--settings`), as Claude runs it: its command with `sh -c`, in the agent's environment
---(the editor's socket and the current session, or `opts.session`), Claude's input with `fields`
---on stdin (or `opts.input` as is). The entry is the first of `opts.matcher` and duet's hook
---`opts.hook` (claude_hook_entry()). Does not wait: wait for the bridge with `wait_exit()`.
---@param child table
---@param event string e.g. "PreToolUse"
---@param fields? table over the payload's session_id, transcript_path, cwd and hook_event_name
---@param opts? { matcher?: string, hook?: string, session?: string, input?: string }
---@return duet.e2e.Bridge
---@return table entry the settings' entry it runs
function E.start_claude_hook(child, event, fields, opts)
  opts = opts or {}
  local entry, info = claude_hook_entry(child, event, { matcher = opts.matcher, hook = opts.hook })
  local payload = vim.tbl_extend("force", {
    session_id = "abc123",
    transcript_path = "/tmp/transcript.jsonl",
    cwd = child.project,
    hook_event_name = event,
  }, fields or {})
  local hook = E.start_hook(child, nil, opts.input or vim.json.encode(payload), {
    command = { "sh", "-c", entry.hooks[1].command },
    env = { NVIM = info.env.NVIM, DUET_SESSION = opts.session or info.env.DUET_SESSION },
  })
  return hook, entry
end

---Run the hook of `event` that `:Duet` gave Claude Code (the Claude-like fake) in its settings
---file (`--settings`), as Claude runs it (E.start_claude_hook()). The hook is duet's `opts.hook`
---(default "status", which must be async; any other must not be): the entry under the event whose
---command ends with that name. Waits until it has exited and returns its exit code, stdout and
---stderr.
---@param child table
---@param event string e.g. "UserPromptSubmit"
---@param fields? table over the payload's session_id, transcript_path, cwd and hook_event_name
---@param session? string the session id (`DUET_SESSION`)
---@param opts? { hook?: string, input?: string } `input`: stdin as is, in place of the payload
---@return { code: integer, stdout: string, stderr: string }
function E.claude_hook(child, event, fields, session, opts)
  opts = opts or {}
  local name = opts.hook or "status"
  local entry = claude_hook_entry(child, event, { hook = name })
  if name == "status" then
    assert(entry.hooks[1].async == true, "the hook of " .. event .. " is not async")
  else
    assert(entry.hooks[1].async == nil, ("the hook %s of %s is async"):format(name, event))
  end
  local hook = E.start_claude_hook(child, event, fields, { hook = name, session = session, input = opts.input })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

---Run the hook of `event` that `:Duet` gave Copilot CLI in its plugin's `hooks.json`
---(`--plugin-dir`), as Copilot runs it: its `bash` string with `sh -c`, with the entry's `env`
---(duet's variables), or without one the agent's environment (`NVIM`, `DUET_SESSION`,
---`DUET_LUA_DIR`), Copilot's PascalCase input with `fields` on stdin. Waits until it has exited
---and returns its exit code, stdout and stderr.
---@param child table
---@param event string e.g. "UserPromptSubmit"
---@param fields? table over the payload's session_id, timestamp, cwd and hook_event_name
---@return { code: integer, stdout: string, stderr: string }
function E.copilot_hook(child, event, fields)
  local info = E.wait_for_info(child)
  local at = vim.fn.index(info.args, "--plugin-dir")
  assert(at >= 0, "no --plugin-dir")
  local path = info.args[at + 2] .. "/hooks.json"
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(path), "\n")).hooks
  local entry = assert(assert(hooks[event], "no hook of " .. event)[1], "no entry of " .. event)
  local payload = vim.tbl_extend("force", {
    session_id = "copilot-1",
    timestamp = "2026-12-13T10:00:00.000Z",
    cwd = child.project,
    hook_event_name = event,
  }, fields or {})
  local env = info.env
  local hook = E.start_hook(child, nil, vim.json.encode(payload), {
    command = { "sh", "-c", entry.bash },
    env = entry.env or { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

---The handlers duet gave Codex for `event` (the `-c hooks.<event>=[…]` in the Codex-like fake's
---arguments, see `E.agent_info`), one per matcher group, in order: each one's command (a shell
---string) and whether it is async. Fails the case when the agent has no such `-c`.
---@param child table
---@param event string e.g. "UserPromptSubmit"
---@return { command: string, async: boolean, timeout: integer }[]
function E.codex_hooks(child, event)
  local info = E.wait_for_info(child)
  local value
  for i = 1, #info.args - 1 do
    if info.args[i] == "-c" and vim.startswith(info.args[i + 1], "hooks." .. event .. "=") then
      value = info.args[i + 1]:sub(#("hooks." .. event .. "=") + 1)
    end
  end
  if not value then
    error(("the agent has no -c hooks.%s: %s"):format(event, vim.inspect(info.args)), 2)
  end
  local handlers = {}
  for handler in value:gmatch("{ hooks = %[{ (.-) }%] }") do
    -- duet's TOML strings use JSON's escapes: the command decodes as JSON.
    local quoted = assert(handler:match('command = (".-"), timeout = '), handler)
    handlers[#handlers + 1] = {
      command = vim.json.decode(quoted),
      async = handler:find("async = true", 1, true) ~= nil,
      timeout = tonumber(handler:match("timeout = (%d+)")),
    }
  end
  return handlers
end

---Run the hook of `event` that duet gave Codex (see `E.codex_hooks`), duet's hook `opts.hook`
---(default "status"), as Codex runs it: its `command` with `sh -c` (Codex runs the user's shell
---with `-c`), Codex's input (codex-cli 0.178.0's shape) with `fields` on stdin, with the agent's
---`NVIM`, `DUET_SESSION` and `DUET_LUA_DIR`. Fails the case when the agent has no such hook, or it
---is not async (`status`) or is (another hook). Waits until it has exited and returns its exit
---code, stdout and stderr.
---@param child table
---@param event string e.g. "UserPromptSubmit"
---@param fields? table over the payload's session_id, transcript_path, cwd, hook_event_name, model,
---  permission_mode and turn_id
---@param opts? { hook?: string, input?: string } `input`: stdin as it is, instead of the payload
---@return { code: integer, stdout: string, stderr: string }
function E.codex_hook(child, event, fields, opts)
  opts = opts or {}
  local name = opts.hook or "status"
  local info = E.wait_for_info(child)
  local found
  for _, handler in ipairs(E.codex_hooks(child, event)) do
    if vim.endswith(handler.command, " " .. name) then
      found = handler
    end
  end
  if not found then
    error(("the agent has no hook %s of %s: %s"):format(name, event, vim.inspect(info.args)), 2)
  end
  if found.async ~= (name == "status") then
    error(("the hook %s of %s is %s"):format(name, event, found.async and "async" or "not async"), 2)
  end
  local command = found.command
  local payload = vim.tbl_extend("force", {
    session_id = "019b-thread",
    transcript_path = vim.NIL,
    cwd = child.project,
    hook_event_name = event,
    model = "gpt-5.5",
    permission_mode = "default",
    turn_id = "turn-1",
  }, fields or {})
  local env = info.env
  local hook = E.start_hook(child, nil, opts.input or vim.json.encode(payload), {
    command = { "sh", "-c", command },
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  local code = hook:wait_exit()
  return { code = code, stdout = hook.stdout, stderr = hook.stderr }
end

---Run the `notify` program duet gave Codex (the `-c notify=[…]` in the Codex-like fake's
---arguments, see `E.agent_info`) as Codex runs it at the end of a turn: `payload` as JSON in
---the last argument, stdin closed, with the agent's `NVIM`, `DUET_SESSION` and `DUET_LUA_DIR`.
---Waits until it has exited and returns its exit code. Fails the case when the agent has no
---`notify`.
---@param child table
---@param payload table the notification (e.g. `{ type = "agent-turn-complete", ["thread-id"] = … }`)
---@param name? string the agent's files (see `E.info_path`): "codex" beside Claude
---@return integer code
function E.codex_notify(child, payload, name)
  local info = E.wait_for_info(child, nil, nil, name)
  local value
  for i = 1, #info.args - 1 do
    if info.args[i] == "-c" and vim.startswith(info.args[i + 1], "notify=") then
      value = info.args[i + 1]:sub(#"notify=" + 1)
    end
  end
  if not value then
    error("the agent has no -c notify: " .. vim.inspect(info.args), 2)
  end
  -- duet's TOML strings use JSON's escapes: the array decodes as JSON.
  local command = vim.json.decode(value)
  table.insert(command, vim.json.encode(payload))
  local env = info.env
  local hook = E.start_hook(child, nil, nil, {
    command = command,
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  return hook:wait_exit()
end

-- The fake gits of `E.slow_git` in the case running.
local slow_gits = {} ---@type duet.test.SlowGit[]

---Put a git that never answers `subcommand` (`h.slow_git`) first on the child's PATH, for the
---git calls the child makes from now on, and give its review's git calls `timeout_ms` when set
---(else the default deadline). `E.new_set` kills what is left of the hung calls after the case.
---@param child table
---@param subcommand string e.g. "diff"
---@param timeout_ms? integer not scaled
---@return duet.test.SlowGit
function E.slow_git(child, subcommand, timeout_ms)
  local slow = h.slow_git(child.home, subcommand)
  slow_gits[#slow_gits + 1] = slow
  child.lua(
    [[
      local bin, ms = ...
      vim.env.PATH = bin .. ":" .. vim.env.PATH
      if ms then
        require("duet.review.source").GIT_TIMEOUT_MS = ms
      end
    ]],
    { slow.bin, timeout_ms }
  )
  return slow
end

---Kill every bridge still running (`E.new_set` does after each case), the terminal UIs of
---`E.focus`, and what is left of the hung calls of `E.slow_git`.
function E.stop_bridges()
  for _, bridge in ipairs(bridges) do
    bridge:kill()
  end
  bridges = {}
  for _, slow in ipairs(slow_gits) do
    slow:kill()
  end
  slow_gits = {}
  for _, ui in pairs(focus_uis) do
    pcall(vim.fn.jobstop, ui.job)
  end
  focus_uis = {}
end

---Tell the child that its terminal gained (`gained`) or lost focus, as a user's terminal does: a
---TUI (`nvim --server <child> --remote-ui`, in a pty of the child's size) attached to the child on
---the first call is sent the terminal's focus report, `CSI I` or `CSI O`, and calls
---nvim_ui_set_focus(), which runs FocusGained or FocusLost. Waits until the child has run it.
---(nvim_input() of `<FocusLost>` runs no FocusLost autocmd, hence the TUI.)
---`E.new_set` stops the TUI after the case.
---@param child table
---@param gained boolean
function E.focus(child, gained)
  local event = gained and "FocusGained" or "FocusLost"
  local ui = focus_uis[child]
  if not ui then
    local size = child.lua([[
      _G.e2e_focus = { FocusGained = 0, FocusLost = 0 }
      vim.api.nvim_create_autocmd({ "FocusGained", "FocusLost" }, {
        callback = function(args)
          _G.e2e_focus[args.event] = _G.e2e_focus[args.event] + 1
        end,
      })
      return { vim.o.columns, vim.o.lines, vim.v.servername }
    ]])
    local env = vim.fn.environ()
    env.TERM = "xterm-256color"
    local job = vim.fn.jobstart({ vim.v.progpath, "--clean", "--server", size[3], "--remote-ui" }, {
      pty = true,
      width = size[1],
      height = size[2],
      env = env,
      clear_env = true,
    })
    assert(job > 0, "focus: cannot start the TUI")
    ui = { job = job }
    focus_uis[child] = ui
    if not h.wait(function()
      return #child.api.nvim_list_uis() > 0
    end, E.TIMEOUT) then
      error("focus: the TUI did not attach", 2)
    end
  end
  local before = child.lua_get("_G.e2e_focus." .. event)
  vim.fn.chansend(ui.job, gained and "\27[I" or "\27[O")
  if not h.wait(function()
    return child.lua_get("_G.e2e_focus." .. event) > before
  end, E.TIMEOUT) then
    error(("focus: the child ran no %s"):format(event), 2)
  end
end

---Write `msg` to the bridge's stdin as one line of JSON.
---@param msg table
function Bridge:send(msg)
  self.proc:write(vim.json.encode(msg) .. "\n")
end

---Send a JSON-RPC request.
---@param id string|number
---@param method string
---@param params? table
function Bridge:request(id, method, params)
  self:send({ jsonrpc = "2.0", id = id, method = method, params = params })
end

---Send a JSON-RPC notification.
---@param method string
---@param params? table
function Bridge:notify(method, params)
  self:send({ jsonrpc = "2.0", method = method, params = params })
end

---The responses so far, in the order they came.
---@return table[]
function Bridge:responses()
  return vim.deepcopy(self.messages)
end

---The response with `id`, or nil.
---@param id string|number
---@return table|nil
function Bridge:response(id)
  for _, msg in ipairs(self.messages) do
    if msg.id == id then
      return msg
    end
  end
  return nil
end

---Wait for the response with `id` and return it. Fails the case with what came if it doesn't.
---@param id string|number
---@param ms? integer default `E.TIMEOUT`, scaled
---@return table response
function Bridge:wait_response(id, ms)
  poll(function()
    return self:response(id) ~= nil or self.code ~= nil
  end, ms)
  local response = self:response(id)
  if not response then
    error(
      ("no response %s from the bridge (exit %s); stdout:\n%s\nstderr:\n%s"):format(
        vim.inspect(id),
        tostring(self.code),
        table.concat(self.lines, "\n"),
        self.stderr
      ),
      2
    )
  end
  return response
end

---Send `initialize` (id "init") and `notifications/initialized`, as an MCP client starts, and
---return the result.
---@return table result
function Bridge:initialize()
  local params = {
    protocolVersion = "2025-06-18",
    capabilities = vim.empty_dict(),
    clientInfo = { name = "duet-test", version = "0" },
  }
  self:request("init", "initialize", params)
  local response = self:wait_response("init")
  self:notify("notifications/initialized")
  return response.result
end

---Wait until the bridge exits and return its exit code. Fails the case if it doesn't.
---@param ms? integer default `E.TIMEOUT`, scaled
---@return integer code
function Bridge:wait_exit(ms)
  if not poll(function()
    return self.code ~= nil
  end, ms) then
    error("the bridge did not exit; stderr:\n" .. self.stderr, 2)
  end
  return self.code
end

---Close the bridge's stdin, as an agent that exits does.
function Bridge:close_stdin()
  self.proc:write(nil)
end

---Kill the bridge if it still runs.
---@param signal? string default "sigkill"
function Bridge:kill(signal)
  if self.code == nil and not self.proc:is_closing() then
    pcall(self.proc.kill, self.proc, signal or "sigkill")
  end
end

---Fail the case unless every line the bridge wrote to stdout is a JSON-RPC 2.0 message: stdout
---carries the protocol only.
function Bridge:assert_clean()
  for i, line in ipairs(self.lines) do
    local msg = self.messages[i]
    if msg.raw ~= nil or msg.jsonrpc ~= "2.0" then
      error(("bridge stdout line %d is not JSON-RPC: %s"):format(i, line), 2)
    end
  end
end

---A directory name for the case: its description, with anything but letters, digits, `.`,
---`_` and `-` replaced.
---@param case table MiniTest case
---@return string
local function case_dir_name(case)
  local name = table.concat(case.desc or {}, "--")
  if case.args and #case.args > 0 then
    name = name .. "--" .. vim.inspect(case.args, { newline = "", indent = "" })
  end
  -- The readable part is cut short; the hash of the whole name keeps names apart.
  return name:gsub("[^%w%._-]+", "_"):sub(1, 100) .. "-" .. vim.fn.sha256(name):sub(1, 12)
end

---The artifacts directory of a case.
---@param case table MiniTest case
---@return string
function E.case_dir(case)
  return vim.fs.joinpath(E.artifacts_dir(), case_dir_name(case))
end

---Write `text` to `path`, or the error that made it.
---@param path string
---@param get fun(): string
local function dump(path, get)
  local ok, text = pcall(get)
  if not ok then
    text = "could not read it: " .. tostring(text) .. "\n"
  end
  local file = io.open(path, "wb")
  if file then
    file:write(text)
    file:close()
  end
end

---What state the child is in for a dump: "alive" (it answers), "blocked" (it waits for a key
---at a prompt and answers only fast API calls such as nvim_get_mode; a headless child shows
---no hit-enter prompt, so this is rare) or "gone" (it exited or crashed: its channel is
---closed, though `child.is_running()` still says true). `note` says why it doesn't answer.
---@param child table
---@return "alive"|"blocked"|"gone" state, string? note
local function dump_state(child)
  if not child.is_running() then
    return "gone", "the child is not running"
  end
  local ok, mode = pcall(child.api.nvim_get_mode)
  if not ok then
    return "gone", "the child does not answer: " .. tostring(mode)
  elseif mode.blocking then
    return "blocked", ("the child is blocked in mode %q (e.g. at a prompt)"):format(mode.mode)
  end
  return "alive"
end

---Leave what the case saw in its artifacts directory: `screen.txt` (the child's screen),
---`terminal.txt` (every terminal buffer), `duet.log`, `notes.txt` (notifications),
---`messages.txt` (`:messages`), `record.bin` (bytes the fake agent read) and `fails.txt`
---(the case's errors), and `state.txt` (whether the child answered), plus a Codex beside Claude's
---`fake_agent.codex.record`, `.events` and `.prompts` when it has them. Each piece that can't be
---read says so in its file: of a child that is gone or blocked, only what the runner reads
---itself is there (`fails.txt`, `record.bin` and `duet.log`).
---@param child table
---@param case table MiniTest case
---@param errors? string[] errors not in the case's fails yet, e.g. a hook's that is raised later
---@return string dir
function E.dump(child, case, errors)
  local dir = E.case_dir(case)
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")
  dump(vim.fs.joinpath(dir, "fails.txt"), function()
    local fails = vim.list_extend(vim.deepcopy(case.exec and case.exec.fails or {}), errors or {})
    return table.concat(fails, "\n\n") .. "\n"
  end)
  dump(vim.fs.joinpath(dir, "record.bin"), function()
    return E.record(child)
  end)
  -- A second agent's own files (Codex beside Claude), copied as they are when it has them.
  for _, path in ipairs({
    E.record_path(child, "codex"),
    E.events_path(child, "codex"),
    E.prompts_path(child, "codex"),
  }) do
    if vim.uv.fs_stat(path) then
      dump(vim.fs.joinpath(dir, vim.fs.basename(path)), function()
        local file = assert(io.open(path, "rb"))
        local text = file:read("*a")
        file:close()
        return text
      end)
    end
  end
  local state, note = dump_state(child)
  dump(vim.fs.joinpath(dir, "state.txt"), function()
    return state .. (note and (": " .. note) or "") .. "\n"
  end)
  -- The child's stdpath("log"), asked when it started (see E.start); else where its
  -- isolated XDG_STATE_HOME puts it on Neovim 0.11 and 0.12 (see h.isolated_env).
  local log_dir = child.log_dir or (child.home .. "/state/nvim")
  dump(vim.fs.joinpath(dir, "duet.log"), function()
    local file = assert(io.open(vim.fs.joinpath(log_dir, "duet.log"), "rb"))
    local text = file:read("*a")
    file:close()
    return text
  end)
  -- The rest needs a child that answers.
  local function need_child()
    if state ~= "alive" then
      error(note, 0)
    end
  end
  dump(vim.fs.joinpath(dir, "screen.txt"), function()
    need_child()
    return tostring(child.get_screenshot()) .. "\n"
  end)
  dump(vim.fs.joinpath(dir, "terminal.txt"), function()
    need_child()
    return child.lua([[
      local out = {}
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[buf].buftype == "terminal" then
          out[#out + 1] = ("==> buffer %d: %s <=="):format(buf, vim.api.nvim_buf_get_name(buf))
          vim.list_extend(out, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
        end
      end
      return table.concat(out, "\n") .. "\n"
    ]])
  end)
  dump(vim.fs.joinpath(dir, "notes.txt"), function()
    need_child()
    return vim.inspect(E.notes(child)) .. "\n"
  end)
  dump(vim.fs.joinpath(dir, "messages.txt"), function()
    need_child()
    return child.cmd_capture("messages") .. "\n"
  end)
  return dir
end

---@class duet.e2e.SetOpts: duet.e2e.ChildOpts
---@field n_retry? integer attempts per case, the first included: a case passes if any attempt does
---  (default 1; e2e sets only)
---@field parametrize? table[] see MiniTest.new_set
---@field hooks? table more hooks, run after the e2e ones (pre) or before them (post)

---A MiniTest set for e2e cases, and its child. Before each case the child is started fresh
---(`E.start`); after a case that failed, its artifacts are dumped (`E.dump`), then the bridges
---of `E.start_bridge` still running are killed and the child is stopped.
---@param opts? duet.e2e.SetOpts
---@return table set, table child
function E.new_set(opts)
  opts = opts or {}
  local child = E.new_child(opts)
  local hooks = opts.hooks or {}
  local cleared = {} -- cases whose artifacts from an earlier run are removed
  local set = MiniTest.new_set({
    n_retry = opts.n_retry,
    parametrize = opts.parametrize,
    hooks = {
      pre_once = hooks.pre_once,
      pre_case = function()
        -- Artifacts from an earlier run of the case are stale; those of an earlier try in
        -- this run (n_retry) are kept.
        local case = MiniTest.current.case
        if case and not cleared[case] then
          cleared[case] = true
          vim.fn.delete(E.case_dir(case), "rf")
        end
        E.start(child)
        if hooks.pre_case then
          hooks.pre_case()
        end
      end,
      post_case = function()
        -- The dump and the stop run even when the set's own hook fails; its error is
        -- raised after them.
        local ok, hook_err = true, nil
        if hooks.post_case then
          ok, hook_err = pcall(hooks.post_case)
        end
        local case = MiniTest.current.case
        if case and case.exec and (#case.exec.fails > 0 or not ok) then
          local dumped, err = pcall(E.dump, child, case, not ok and { "post_case hook: " .. tostring(hook_err) } or nil)
          if not dumped then
            MiniTest.add_note("e2e: cannot dump the artifacts: " .. tostring(err))
          end
        end
        E.stop_bridges()
        child.stop()
        if not ok then
          error(hook_err, 0)
        end
      end,
      post_once = function()
        local ok, hook_err = true, nil
        if hooks.post_once then
          ok, hook_err = pcall(hooks.post_once)
        end
        child.stop()
        if not ok then
          error(hook_err, 0)
        end
      end,
    },
  })
  return set, child
end

return E
