-- Acceptance tests of the question hook (issue #797): `:Duet` starts Claude Code (the Claude-like
-- fake) with `--settings <run dir>/settings.json`, whose PreToolUse hook of AskUserQuestion runs
-- duet's hook bridge (`hook.lua ask_user`). The case is Claude: it runs that hook's command, as
-- Claude runs it (`sh -c`, with the agent's environment), with an AskUserQuestion payload on
-- stdin, and reads its stdout and exit code. The questions open in duet's question popup over the
-- agent's terminal, and the user answers with the popup's keys.
--
-- That the real `claude` takes the answers, shows its own dialog after the hand-back key or a hook
-- timeout, needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local DISMISSED = "The user dismissed the question."

local T, child = e.new_set({
  claude = true,
  -- The cases type the popup's keys right after it opens.
  config = { review = { key_guard_ms = 0 } },
})

---Run setup() again with `config` over the options of the set (the Claude-like fake as claude).
---@param config table
local function reconfigure(config)
  child.lua("require('duet').setup(vim.tbl_deep_extend('force', require('duet.config').user_opts(), ...))", { config })
end

---The PreToolUse entries of the settings file `:Duet` gave the agent, or nil without them.
---@return table|nil
local function pre_tool_use()
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  if at < 0 then
    return nil
  end
  return vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks.PreToolUse
end

---The entry of `matcher` among `entries`, or nil.
---@param entries table|nil
---@param matcher string
---@return table|nil
local function entry_of(entries, matcher)
  for _, entry in ipairs(entries or {}) do
    if entry.matcher == matcher then
      return entry
    end
  end
  return nil
end

-- A question of AskUserQuestion's input (Claude Code 2.1.348): three options.
local QUESTION = {
  question = "Which database?",
  header = "Database",
  options = {
    { label = "Postgres", description = "the server one" },
    { label = "SQLite", description = "a file" },
    { label = "MySQL", description = "the other server one" },
  },
  multiSelect = false,
}

---The fields of AskUserQuestion's PreToolUse input with `questions` (default: QUESTION).
---@param questions? table
---@return table
local function fields(questions)
  return {
    permission_mode = "default",
    tool_name = "AskUserQuestion",
    tool_input = { questions = questions or { QUESTION } },
    tool_use_id = "toolu_01",
  }
end

---Run `:Duet`, wait for the agent's input box, leave Terminal mode.
local function open()
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  e.normal_mode(child)
end

---Run the agent's question hook as Claude does, with `questions` (or the raw `tool_input`).
---@param questions? table
---@param tool_input? table
---@return duet.e2e.Bridge
local function ask(questions, tool_input)
  local payload = fields(questions)
  if tool_input then
    payload.tool_input = tool_input
  end
  return (e.start_claude_hook(child, "PreToolUse", payload, { matcher = "AskUserQuestion" }))
end

---The hook's exit code, its stdout decoded (nil when empty) and stderr, once it has exited.
---@param hook duet.e2e.Bridge
---@return table
local function outcome(hook)
  local code = hook:wait_exit()
  local out = hook.stdout ~= "" and vim.json.decode(hook.stdout) or nil
  return { code = code, stdout = out, stderr = hook.stderr }
end

-- No decision: Claude asks in its own dialog.
local NONE = { code = 0, stderr = "" }

---The allow that answers `questions` with `answers`: `updatedInput` is the tool's input with them.
---@param questions table
---@param answers table<string, string>
---@return table
local function allow(questions, answers)
  return {
    code = 0,
    stderr = "",
    stdout = {
      hookSpecificOutput = {
        hookEventName = "PreToolUse",
        permissionDecision = "allow",
        updatedInput = { questions = questions, answers = answers },
      },
    },
  }
end

---The question popup's lines and title, whether it has the focus; nil without one.
---@return table|nil
local function popup()
  local got = child.lua([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "duet_ask" then
        local title = vim.api.nvim_win_get_config(win).title
        return {
          lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
          title = type(title) == "table" and title[1][1] or title,
          current = vim.api.nvim_get_current_win() == win,
        }
      end
    end
    return vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until the popup is open and focused (its title `title` when given); returns it.
---@param title? string
---@return table
local function wait_popup(title)
  local got
  if
    not h.wait(function()
      got = popup()
      return got ~= nil and got.current and (title == nil or got.title == title)
    end, e.TIMEOUT)
  then
    error(("no question popup %s: %s"):format(title or "", vim.inspect(got)), 2)
  end
  return got
end

---Wait until the popup is gone.
local function wait_gone()
  if not h.wait(function()
    return popup() == nil
  end, e.TIMEOUT) then
    error("the question popup is still open", 2)
  end
end

-- Criteria 5, 7: the hook in Claude's settings ---------------------------------------------

T[":Duet gives Claude the question hook: hook.lua ask_user, ask.timeout; none with ask.enabled = false"] = function()
  reconfigure({ ask = { timeout = 120 } })
  e.open_claude(child)
  local pre = pre_tool_use()
  local entry = assert(entry_of(pre, "AskUserQuestion"), "no AskUserQuestion entry: " .. vim.inspect(pre))
  eq({ entry.hooks[1].type, entry.hooks[1].timeout, entry.hooks[1].async }, { "command", 120, nil })
  eq(vim.endswith(entry.hooks[1].command, "/bridge/hook.lua ask_user"), true)

  reconfigure({ ask = { enabled = false } })
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 2)
  pre = pre_tool_use()
  eq(entry_of(pre, "AskUserQuestion"), nil)
  -- The plan hook stays.
  eq(entry_of(pre, "ExitPlanMode") ~= nil, true)
end

-- Criteria 1 to 4: the popup through the hook ----------------------------------------------

T["question hook: three options open the popup; picking the second allows with its label"] = function()
  open()
  local hook = ask()
  local p = wait_popup(" Database ")
  local text = table.concat(p.lines, "\n")
  for _, label in ipairs({ "1. Postgres", "the server one", "2. SQLite", "3. MySQL", "4. Type your own answer…" }) do
    eq({ label, text:find(label, 1, true) ~= nil }, { label, true })
  end
  eq(hook.code, nil)
  e.type(child, "2")
  eq(outcome(hook), allow({ QUESTION }, { ["Which database?"] = "SQLite" }))
  wait_gone()
  -- The answers went to Claude as the hook's output, not as a prompt.
  eq(e.prompts(child), {})
end

T["question hook: two questions, one multi-select: both answers, the labels joined with ', '"] = function()
  open()
  local caches = {
    question = "Which caches?",
    header = "Cache",
    options = {
      { label = "A", description = "a" },
      { label = "B", description = "b" },
      { label = "C", description = "c" },
    },
    multiSelect = true,
  }
  local hook = ask({ QUESTION, caches })
  wait_popup(" Database  1/2 ")
  e.type(child, "1")
  wait_popup(" Cache  2/2 ")
  e.type(child, "1", "3")
  h.wait(function()
    return table.concat(popup().lines, "\n"):find("3. [x] C", 1, true) ~= nil
  end)
  e.type(child, "<CR>")
  eq(outcome(hook), allow({ QUESTION, caches }, { ["Which database?"] = "Postgres", ["Which caches?"] = "A, C" }))
end

T["question hook: a typed answer is the answer's text"] = function()
  open()
  local hook = ask()
  wait_popup()
  e.type(child, "i")
  e.wait_for_mode(child, "i")
  e.type(child, "DuckDB, embedded", "<CR>")
  eq(outcome(hook), allow({ QUESTION }, { ["Which database?"] = "DuckDB, embedded" }))
end

T["question hook: Esc denies with the dismissed reason"] = function()
  open()
  local hook = ask()
  wait_popup()
  e.type(child, "<Esc>")
  eq(outcome(hook), {
    code = 0,
    stderr = "",
    stdout = {
      hookSpecificOutput = {
        hookEventName = "PreToolUse",
        permissionDecision = "deny",
        permissionDecisionReason = DISMISSED,
      },
    },
  })
  wait_gone()
end

T["question hook: t hands the question back: no decision, so Claude shows its own dialog"] = function()
  open()
  local hook = ask()
  local p = wait_popup()
  -- The key help names it (wrapped to the popup's width: one line of words).
  eq(table.concat(p.lines, " "):gsub("%s+", " "):find("t agent's dialog", 1, true) ~= nil, true)
  e.type(child, "t")
  eq(outcome(hook), NONE)
  wait_gone()
  -- The session no longer waits: the next question opens.
  hook = ask()
  wait_popup()
  e.type(child, "1")
  eq(outcome(hook), allow({ QUESTION }, { ["Which database?"] = "Postgres" }))
end

-- Criterion 6: fail open --------------------------------------------------------------------

T["question hook: a malformed payload gives no decision and opens no popup"] = function()
  open()
  local one_option = vim.tbl_extend("force", QUESTION, { options = { { label = "Only" } } })
  for _, hook in ipairs({ ask({ one_option }), ask(nil, { other = true }) }) do
    eq(outcome(hook), NONE)
    eq(hook.stdout, "")
  end
  h.settle(700)
  eq(popup(), nil)
end

-- The hook process gone: the popup closes ---------------------------------------------------

T["question hook: Claude's hook timeout kills the hook; the popup closes"] = function()
  open()
  local env = e.wait_for_info(child).env
  -- The hook bridge itself (not under `sh -c`), so the kill reaches it, as Claude's does.
  local hook = e.start_hook(child, "ask_user", vim.json.encode(fields()), {
    env = { NVIM = env.NVIM, DUET_SESSION = env.DUET_SESSION },
  })
  wait_popup()
  hook:kill()
  wait_gone()
  -- The session's slot is free again.
  eq(child.lua_get("require('duet.ask').busy(require('duet.terminal').list()[1].id)"), false)
end

return T
