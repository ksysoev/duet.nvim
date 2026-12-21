-- Acceptance tests of plan review (issue #24): `:Duet` starts Claude Code (the Claude-like fake)
-- with `--settings <run dir>/settings.json`, whose PreToolUse hook of ExitPlanMode runs duet's
-- hook bridge. The case is Claude: it runs that hook's command, as Claude runs it (`sh -c`, with
-- the agent's environment), with an ExitPlanMode payload on stdin, and reads its stdout and exit
-- code. The plan opens as a document review; the user annotates it with the review's keys and
-- ends it with `q`, `Q` or `:tabclose`. And `:checkhealth duet` warns about another
-- ExitPlanMode hook in Claude Code's settings.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local PLAN = "# Plan\n\n1. Read the config\n2. Parse it\n3. Write the cache\n"

-- What Claude Code gives the hook (https://code.claude.com/docs/en/hooks: PreToolUse input; for
-- ExitPlanMode, the plan and the plan file injected into tool_input).
local PAYLOAD = vim.json.encode({
  session_id = "abc123",
  transcript_path = "/tmp/transcript.jsonl",
  cwd = "/tmp",
  permission_mode = "plan",
  hook_event_name = "PreToolUse",
  tool_name = "ExitPlanMode",
  tool_input = { plan = PLAN, planFilePath = "/tmp/no-such-plan.md" },
  tool_use_id = "toolu_01",
})

local T, child = e.new_set({
  claude = true,
  -- The cases type the review's keys right after it opens, from the agent's terminal.
  config = { review = { key_guard_ms = 0 } },
})

---Run setup() again with `config` over the options of the set (the Claude-like fake as claude).
---@param config table
local function reconfigure(config)
  child.lua("require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))", { config })
end

---The PreToolUse entries of the settings file `:Duet` gave the agent, or nil without `--settings`.
---@return table|nil
local function agent_settings()
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  if at < 0 then
    return nil
  end
  return vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks.PreToolUse
end

---Run the agent's plan hook as Claude does: its command with `sh -c`, in the agent's
---environment (the editor's socket and the session), `payload` on stdin.
---@param payload? string
---@return duet.e2e.Bridge
local function run_hook(payload)
  local hook = assert(agent_settings(), "no --settings")[1].hooks[1]
  local env = e.wait_for_info(child).env
  return e.start_hook(child, nil, payload or PAYLOAD, {
    command = { "sh", "-c", hook.command },
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION },
  })
end

---The hook's exit code and its stdout, decoded (nil when empty), once it has exited.
---@param hook duet.e2e.Bridge
---@return table
local function outcome(hook)
  local code = hook:wait_exit()
  local out = hook.stdout ~= "" and vim.json.decode(hook.stdout) or nil
  return { code = code, stdout = out, stderr = hook.stderr }
end

---The decision a hook's stdout gives Claude.
local function decision(kind, reason)
  return {
    hookSpecificOutput = { hookEventName = "PreToolUse", permissionDecision = kind, permissionDecisionReason = reason },
  }
end

-- No decision: Claude asks the user itself.
local NONE = { code = 0, stderr = "" }

---Wait until a review shows the plan; return `{ title, buffer name, header lines }`.
---@return table
local function wait_review()
  local got
  if
    not h.wait(function()
      got = child.lua([[
      local view = require("duet.review.ui").current()
      if not view or not view.shown then
        return vim.NIL
      end
      local buf = vim.api.nvim_win_get_buf(view.renderer:windows().new)
      return {
        view.shown,
        vim.api.nvim_buf_get_name(buf),
        vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(view:header_window()), 0, -1, false),
      }
    ]])
      return got ~= vim.NIL
    end, e.TIMEOUT)
  then
    error("no review shows the plan", 2)
  end
  return got
end

---Type `keys` (ending with the annotation's text and <C-s>), then wait until it is saved.
---@param ... string
local function annotate(...)
  local before = child.lua_get("require('duet.review.ui').current().store:count()")
  e.type(child, ...)
  if
    not h.wait(function()
      return child.lua_get("require('duet.review.ui').current().store:count()") > before
    end, e.TIMEOUT)
  then
    error("the annotation was not saved", 2)
  end
end

---Wait until the review of the current tab is gone.
local function wait_closed()
  if not h.wait(function()
    return child.lua_get("require('duet.review.ui').current() == nil")
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

-- Criterion 1, 4: the hook in Claude's settings ----------------------------------------------

T[":Duet gives Claude the plan hook: hook.lua plan_review, plan.timeout; none with plan.enabled = false"] = function()
  reconfigure({ plan = { timeout = 120 } })
  e.open_claude(child)
  local pre = assert(agent_settings(), "no --settings")
  -- The plan hook first, then the question hook (tests/e2e/test_ask_hook.lua).
  eq(#pre, 2)
  eq({ pre[1].matcher, pre[2].matcher }, { "ExitPlanMode", "AskUserQuestion" })
  eq({ pre[1].hooks[1].type, pre[1].hooks[1].timeout }, { "command", 120 })
  eq(vim.endswith(pre[1].hooks[1].command, "/bridge/hook.lua plan_review"), true)

  reconfigure({ plan = { enabled = false } })
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  -- Only the question hook is left.
  eq(
    vim.tbl_map(function(entry)
      return entry.matcher
    end, agent_settings() or {}),
    { "AskUserQuestion" }
  )
end

-- Criteria 2, 3, 4, 5: the review through the hook -----------------------------------------

T["plan hook: the plan opens; q with annotations denies with them, so Claude revises"] = function()
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  local hook = run_hook()
  local shown = wait_review()
  -- In front, in Normal mode, though the user was typing in the agent's terminal.
  e.wait_for_mode(child, "n")
  eq({ shown[1], shown[2] }, { "plan.md", "duet://doc/plan.md" })
  eq(vim.tbl_contains(shown[3], child.lua_get("require('duet.plan').HEADER")), true)
  -- No winbar (#528): the header names the plan.
  eq(
    child.lua_get("vim.tbl_map(function(win) return vim.wo[win].winbar end, vim.api.nvim_tabpage_list_wins(0))"),
    { "", "" }
  )
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), {
    "# Plan",
    "",
    "1. Read the config",
    "2. Parse it",
    "3. Write the cache",
  })
  eq(hook.code, nil)
  annotate("4G", "a", "which parser?", "<C-s>")
  e.type(child, "q")
  eq(
    outcome(hook),
    { code = 0, stdout = decision("deny", HEADER .. "\n\n## plan.md:4 ( )\nwhich parser?\n"), stderr = "" }
  )
  wait_closed()
  -- The annotations went to Claude as the hook's reason, not as a prompt.
  eq(e.prompts(child), {})
end

T["plan hook: a clean q gives no decision (Claude asks); Q and :tabclose too"] = function()
  e.open_claude(child)
  local hook = run_hook()
  wait_review()
  e.type(child, "q")
  eq(outcome(hook), NONE)
  wait_closed()

  hook = run_hook()
  wait_review()
  e.type(child, "Q")
  eq(outcome(hook), NONE)
  wait_closed()

  hook = run_hook()
  wait_review()
  e.cmd(child, "tabclose")
  eq(outcome(hook), NONE)
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(e.prompts(child), {})
end

-- #582: the plan's review is a document review with a description (plan.HEADER), shown in the
-- header with 'wrap'.
T["plan hook: the header fits the description again when a :topleft vsplit narrows it, and once it closes"] = function()
  e.open_claude(child)
  local hook = run_hook()
  wait_review()
  ---The header's width, height and the rows its text takes.
  local function header()
    return child.lua([[
      local win = require("duet.review.ui").current():header_window()
      return {
        width = vim.api.nvim_win_get_width(win),
        height = vim.api.nvim_win_get_height(win),
        rows = vim.api.nvim_win_text_height(win, {}).all,
      }
    ]])
  end
  local wide = header()
  eq(wide, { width = 120, height = 2, rows = 2 })
  -- Another window takes the tab's left side: the description wraps onto more rows, all shown.
  e.cmd(child, "topleft 95vsplit")
  local narrow
  if
    not h.wait(function()
      narrow = header()
      return narrow.width < 120 and narrow.height == narrow.rows
    end, e.TIMEOUT)
  then
    error("the header does not show its whole text: " .. vim.inspect(narrow))
  end
  eq(narrow.width, 24)
  eq(narrow.height > 2, true)
  -- That window closes: the header shrinks back.
  e.cmd(child, "close")
  if not h.wait(function()
    return vim.deep_equal(header(), wide)
  end, e.TIMEOUT) then
    error("the header did not shrink back: " .. vim.inspect(header()))
  end
  e.type(child, "q")
  eq(outcome(hook), NONE)
end

T["plan hook: plan.approve = 'allow' makes a clean q allow"] = function()
  reconfigure({ plan = { approve = "allow" } })
  e.open_claude(child)
  local hook = run_hook()
  wait_review()
  e.type(child, "q")
  -- The allow echoes the tool's input: Claude Code takes an allow of ExitPlanMode only with it.
  local want = decision("allow", "The user approved the plan in duet.")
  want.hookSpecificOutput.updatedInput = vim.json.decode(PAYLOAD).tool_input
  eq(outcome(hook), { code = 0, stdout = want, stderr = "" })
end

T["plan hook: Claude's hook timeout kills the hook; the review stays open and q sends a prompt"] = function()
  e.open_claude(child)
  local env = e.wait_for_info(child).env
  -- The hook bridge itself (not under `sh -c`), so the kill reaches it, as Claude's does.
  local hook =
    e.start_hook(child, "plan_review", PAYLOAD, { env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION } })
  wait_review()
  hook:kill()
  if
    not h.wait(function()
      return #child.lua_get("require('duet.review.waiting').state().prompting") == 1
    end, e.TIMEOUT)
  then
    error("the review still waits for the hook", 1)
  end
  annotate("4G", "a", "which parser?", "<C-s>")
  e.type(child, "q")
  eq(e.wait_for_prompts(child, 1), { HEADER .. "\n\n## plan.md:4 ( )\nwhich parser?\n" })
  wait_closed()
end

T["plan hook: a payload without a plan gives no decision and opens nothing"] = function()
  e.open_claude(child)
  local hook =
    run_hook(vim.json.encode({ hook_event_name = "PreToolUse", tool_name = "ExitPlanMode", tool_input = {} }))
  eq(outcome(hook), NONE)
  eq(#child.api.nvim_list_tabpages(), 1)
end

-- Criterion 6: the health check ------------------------------------------------------------

T[":checkhealth duet warns about another ExitPlanMode hook in Claude Code's settings"] = function()
  local config_dir = child.home .. "/claude"
  child.lua("vim.env.CLAUDE_CONFIG_DIR = ...", { config_dir })
  vim.fn.mkdir(config_dir, "p")
  local function report()
    e.cmd(child, "checkhealth duet")
    return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end
  eq(report():find("OK plan review: no other ExitPlanMode hook found", 1, true) ~= nil, true)
  vim.fn.writefile({
    vim.json.encode({
      hooks = {
        PreToolUse = { { matcher = "ExitPlanMode", hooks = { { type = "command", command = "other-plan-review" } } } },
      },
    }),
  }, config_dir .. "/settings.json")
  local text = report()
  eq(
    text:find('settings.json: PreToolUse hook "ExitPlanMode": other-plan-review runs with duet\'s plan review', 1, true)
      ~= nil,
    true
  )
end

return T
