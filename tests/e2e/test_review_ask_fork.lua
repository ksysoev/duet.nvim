-- Acceptance tests of a review's side conversation (`c`) with Codex CLI, pi and opencode v1: it
-- starts as a read-only fork of the main session's conversation, once duet knows its id from the
-- status hook, and fresh, still read-only, without one. With Copilot CLI and Kiro CLI, which
-- cannot fork at launch, it starts fresh and read-only. Everything goes through `:Duet`, `:Duet
-- review`, the review's keys and the hook commands the CLIs (or opencode's plugin) run; the agents
-- are the fake in its Codex-like, pi-like, opencode-like, Copilot-like and Kiro-like modes, which
-- record their arguments, environment and each prompt they take in. Claude Code's fork is in
-- tests/e2e/test_review_ask.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The child of the case running: each set's hook sets it.
local child

-- The project: mod.lua (a b c d) is committed, then b changes to B.
local function project()
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b", "c", "d" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B", "c", "d" } }, message = "change" },
  }, { root = child.project })
end

---@param opts? duet.e2e.SetOpts
---@return table set
local function new_set(opts)
  local set, own
  opts = vim.tbl_deep_extend("force", { config = { review = { key_guard_ms = 0 } } }, opts or {})
  opts.hooks = {
    pre_case = function()
      child = own
      project()
    end,
  }
  set, own = e.new_set(opts)
  return set
end

---The side sessions' jobs.
---@return integer[]
local function side_jobs()
  return child.lua([[
    local out = {}
    for _, s in ipairs(require("duet.terminal").list()) do
      if s.side and s.job then
        out[#out + 1] = s.job
      end
    end
    return out
  ]])
end

---The side session's run dir.
---@return string
local function side_run_dir()
  return child.lua([[
    for _, s in ipairs(require("duet.terminal").list()) do
      if s.side then
        return s.run_dir
      end
    end
  ]])
end

---What the side agent wrote of itself at its start (its args and env).
---@return table
local function side_info()
  local pid = child.lua_get("vim.fn.jobpid(...)", { (assert(side_jobs()[1], "no side job")) })
  return e.wait_for_info(child, function(info)
    return info.pid == pid
  end)
end

---The args the side agent was started with.
---@return string[]
local function side_args()
  return side_info().args
end

---From the main agent's terminal, ask about line 2 of mod.lua in a `:Duet review` of the last commit,
---and give the side agent's first prompt and args.
---@return string prompt
---@return string[] args
local function ask_side()
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.cmd(child, "wincmd p")
  e.cmd(child, "Duet review HEAD~1 HEAD")
  -- Its one file shows at once.
  if
    not h.wait(function()
      return child.lua_get("(require('duet.review.ui').current() or {}).shown == 'mod.lua'")
    end, e.TIMEOUT)
  then
    error("no review of mod.lua shown")
  end
  -- The cursor in the new side's window.
  child.lua("vim.api.nvim_set_current_win(require('duet.review.ui').current():windows().new)")
  e.type(child, "2G", "c", "why?", "<C-s>")
  local prompt = e.wait_for_prompts(child, 1)[1]
  return prompt, side_args()
end

---The value after the flag `name` in `args`; nil without it.
---@param args string[]
---@param name string
---@return string|nil
local function flag(args, name)
  for i, arg in ipairs(args) do
    if arg == name then
      return args[i + 1]
    end
  end
  return nil
end

---The index of the first `word` in `args`; nil without it.
---@param args string[]
---@param word string
---@return integer|nil
local function index(args, word)
  for i, arg in ipairs(args) do
    if arg == word then
      return i
    end
  end
  return nil
end

---The intro `prompt` starts with: "fresh" (conversation.INTRO), "fork" (fork_intro(false)), or "other".
---@param prompt string
---@return string
local function intro(prompt)
  local conversation = require("duet.review.conversation")
  if vim.startswith(prompt, conversation.INTRO .. "\n\nUnder review: HEAD~1..HEAD (1 commit)") then
    return "fresh"
  elseif vim.startswith(prompt, conversation.fork_intro(false) .. "\n\nUnder review: HEAD~1..HEAD (1 commit)") then
    return "fork"
  end
  return "other"
end

local T = MiniTest.new_set()

-- Codex ---------------------------------------------------------------------------------------

local READ_ONLY = { "--sandbox", "read-only", "--ask-for-approval", "never" }

local codex = new_set({ codex = true })
T["with Codex"] = codex

codex["c starts `codex fork <id>` with duet's -c overrides, read-only"] = function()
  e.open_codex(child)
  local main_args = e.wait_for_info(child).args
  eq({ index(main_args, "fork"), index(main_args, "read-only") }, {})
  eq(e.codex_hook(child, "UserPromptSubmit", { session_id = "m1" }).code, 0)
  local prompt, args = ask_side()
  eq(intro(prompt), "fork")
  local at = assert(index(args, "fork"), "no fork")
  eq(args[at + 1], "m1")
  -- Before duet's first -c, so they apply to the fork.
  eq(at < assert(index(args, "-c")), true)
  eq(
    vim.iter(args):any(function(arg)
      return vim.startswith(arg, "mcp_servers.duet.command=")
    end),
    true
  )
  eq(vim.list_slice(args, #args - 3), READ_ONLY)
  -- A follow-up goes to the same session.
  e.wait_for_mode(child, "t")
  e.type(child, "and then?", "<CR>")
  eq(e.wait_for_prompts(child, 2)[2], "and then?")
  eq(#side_jobs(), 1)
end

codex["without a conversation id the session starts fresh, read-only"] = function()
  e.open_codex(child)
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq(index(args, "fork"), nil)
  eq(vim.list_slice(args, #args - 3), READ_ONLY)
  eq(e.notes(child), {})
end

local sandboxed =
  new_set({ codex = true, config = { agents = { codex = { args = { "--sandbox", "workspace-write" } } } } })
T["with Codex and a sandbox in its args"] = sandboxed

sandboxed["only the side session leaves it out"] = function()
  e.open_codex(child)
  local main_args = e.wait_for_info(child).args
  eq(flag(main_args, "--sandbox"), "workspace-write")
  eq(e.codex_hook(child, "UserPromptSubmit", { session_id = "m1" }).code, 0)
  local _, args = ask_side()
  eq({ index(args, "workspace-write"), flag(args, "--sandbox") }, { nil, "read-only" })
  eq(flag(args, "fork"), "m1")
end

-- pi ------------------------------------------------------------------------------------------

---Set duet up with pi as the agent, its `cmd` the fake agent's in its pi-like mode.
local function setup_pi()
  child.lua(
    [[
    local env = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup({ agent = "pi", agents = { pi = { cmd = cmd, env = env } }, review = { key_guard_ms = 0 } })
  ]],
    {
      {
        FAKE_AGENT_MODE = "pi",
        FAKE_AGENT_RECORD = e.record_path(child),
        FAKE_AGENT_EVENTS = e.events_path(child),
        FAKE_AGENT_INFO = e.info_path(child),
        FAKE_AGENT_PROMPTS = e.prompts_path(child),
      },
    }
  )
end

---Run the hook command duet's extension runs on the pi event `event`, with duet's payload as its
---last argument, as the extension does. Waits for its exit.
---@param event string
---@param fields table over `{ hook_event_name = event }`
local function pi_hook(event, fields)
  local session = assert(e.session(child))
  local env = e.wait_for_info(child).env
  local source = table.concat(vim.fn.readfile(session.run_dir .. "/pi/duet.ts"), "\n")
  local hooks = vim.json.decode((assert(source:match("\nconst hooks = ([^\n]*);\n"), "no `const hooks`")))
  local found = vim.iter(hooks):find(function(hook)
    return hook.event == event
  end)
  assert(found, "no hook of " .. event)
  local payload = vim.tbl_extend("force", { hook_event_name = event }, fields)
  local hook = e.start_hook(child, nil, nil, {
    command = vim.list_extend(vim.deepcopy(found.command), { vim.json.encode(payload) }),
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  eq(hook:wait_exit(), 0)
end

local pi = new_set()
T["with pi"] = pi

pi["before a message there is nothing to fork: c starts pi fresh, without its edit tools"] = function()
  setup_pi()
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  -- A new session: pi has saved no file of it.
  pi_hook("session_start", { session_id = "p1", idle = true, empty = true })
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq({ flag(args, "--fork"), flag(args, "--exclude-tools") }, { nil, "edit,write" })
end

pi["c starts pi with --fork <id> and duet's files, without its edit tools"] = function()
  setup_pi()
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  pi_hook("session_start", { session_id = "p1", idle = true, empty = true })
  pi_hook("input", { session_id = "p1", idle = false })
  local prompt, args = ask_side()
  eq(intro(prompt), "fork")
  local run_dir = side_run_dir()
  eq(
    { flag(args, "--fork"), flag(args, "--exclude-tools"), flag(args, "-e"), flag(args, "--append-system-prompt") },
    { "p1", "edit,write", run_dir .. "/pi/duet.ts", run_dir .. "/system-prompt.md" }
  )
  -- A follow-up goes to the same session.
  e.wait_for_mode(child, "t")
  e.type(child, "and then?", "<CR>")
  eq(e.wait_for_prompts(child, 2)[2], "and then?")
end

-- opencode -----------------------------------------------------------------------------------

---Open the agent of a `{ opencode = true }` set (v1 1.19.6) and give the hook command of duet's
---status plugin in its run dir, with the agent's environment to run it in.
---@return string[] command
---@return table<string, string> env
local function open_opencode()
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  e.wait_for_event(child, "ready")
  local session = assert(e.session(child))
  local source = table.concat(vim.fn.readfile(session.run_dir .. "/plugin/duet-nvim-status.js"), "\n")
  local line = assert(source:match("\nconst command = (%b[]);\n"), "no command in the plugin")
  return vim.json.decode(line), e.wait_for_info(child).env
end

---Run the status hook as duet's plugin runs it, with opencode v1's `session.status` of the session
---`id` on stdin. Waits for its exit.
---@param command string[]
---@param env table<string, string>
---@param id string
local function opencode_busy(command, env, id)
  local payload = { id = "evt_1", type = "session.status", properties = { sessionID = id, status = { type = "busy" } } }
  local hook = e.start_hook(child, nil, vim.json.encode(payload), {
    command = command,
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION, DUET_LUA_DIR = env.DUET_LUA_DIR },
  })
  eq(hook:wait_exit(), 0)
end

---The `permission` of the OPENCODE_CONFIG_CONTENT in `env`, decoded (nil without either).
---@param env table<string, string>
---@return table|nil
local function opencode_permission(env)
  local text = env.OPENCODE_CONFIG_CONTENT
  return text and vim.json.decode(text).permission or nil
end

local opencode = new_set({ opencode = true })
T["with opencode"] = opencode

opencode["c starts opencode v1 with --session <id> --fork, its edit tools denied"] = function()
  local command, env = open_opencode()
  eq(opencode_permission(env), nil)
  opencode_busy(command, env, "ses_m1")
  local prompt, args = ask_side()
  eq(intro(prompt), "fork")
  eq(vim.list_slice(args, #args - 2), { "--session", "ses_m1", "--fork" })
  eq(opencode_permission(side_info().env), { edit = "deny" })
  -- A follow-up goes to the same session.
  e.wait_for_mode(child, "t")
  e.type(child, "and then?", "<CR>")
  eq(e.wait_for_prompts(child, 2)[2], "and then?")
  eq(#side_jobs(), 1)
end

opencode["without a conversation id the session starts fresh, its edit tools denied"] = function()
  open_opencode()
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq({ index(args, "--fork"), index(args, "--session") }, {})
  eq(opencode_permission(side_info().env), { edit = "deny" })
end

-- Copilot CLI and Kiro CLI ---------------------------------------------------------------------

---Set duet up with `agent` as the agent, its `cmd` the fake agent's in that agent's mode, its
---`--version` `version`, and `env` over the fake's.
---@param agent "copilot"|"kiro"
---@param version string
---@param env? table<string, string>
---@param args? string[] its `args`
local function setup_fake(agent, version, env, args)
  child.lua(
    [[
    local agent, env, args = ...
    local cmd = require("duet.agents").get("fake").cmd
    require("duet").setup({
      agent = agent,
      agents = { [agent] = { cmd = cmd, env = env, args = args } },
      review = { key_guard_ms = 0 },
    })
  ]],
    {
      agent,
      vim.tbl_extend("force", {
        FAKE_AGENT_MODE = agent,
        FAKE_AGENT_RECORD = e.record_path(child),
        FAKE_AGENT_EVENTS = e.events_path(child),
        FAKE_AGENT_INFO = e.info_path(child),
        FAKE_AGENT_PROMPTS = e.prompts_path(child),
        FAKE_AGENT_VERSION_LINE = version,
      }, env or {}),
      args or {},
    }
  )
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  e.wait_for_event(child, "ready")
end

local others = new_set()
T["with Copilot CLI and Kiro CLI"] = others

others["c starts Copilot CLI fresh, with --deny-tool=write last"] = function()
  setup_fake("copilot", "GitHub Copilot CLI 1.0.128.")
  eq(index(e.wait_for_info(child).args, "--deny-tool=write"), nil)
  eq(e.copilot_hook(child, "UserPromptSubmit", { session_id = "c1" }).code, 0)
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq(args[#args], "--deny-tool=write")
end

others["c starts Copilot CLI without the --continue of its args, which the main session has"] = function()
  setup_fake("copilot", "GitHub Copilot CLI 1.0.128.", nil, { "--continue", "--model", "m" })
  local main_args = e.wait_for_info(child).args
  eq({ index(main_args, "--continue") ~= nil, flag(main_args, "--model") }, { true, "m" })
  eq(e.copilot_hook(child, "UserPromptSubmit", { session_id = "c1" }).code, 0)
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq({ index(args, "--continue"), flag(args, "--model"), args[#args] }, { nil, "m", "--deny-tool=write" })
end

others["c starts Kiro CLI fresh, its agent file without the write tools, writes denied"] = function()
  setup_fake("kiro", "kiro-cli 3.10.2", { KIRO_HOME = h.tmp_dir() })
  local main = assert(e.session(child))
  local function agent_file(run_dir)
    return vim.json.decode(table.concat(vim.fn.readfile(run_dir .. "/kiro-home/agents/duet-nvim.json"), "\n"))
  end
  eq(agent_file(main.run_dir).excludedTools, nil)
  local prompt, args = ask_side()
  eq(intro(prompt), "fresh")
  eq(vim.list_slice(args, 1, 4), { "chat", "--v3", "--agent", "duet-nvim" })
  local agent = agent_file(side_run_dir())
  eq(agent.excludedTools, { "fs_write", "fs_append", "str_replace", "delete_file" })
  local rules = agent.permissions.rules
  eq(rules[#rules], { capability = "fs_write", match = { "**" }, effect = "deny" })
end

return T
