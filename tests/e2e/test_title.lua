-- Acceptance tests of the terminal title (issue #535): with `title.enabled`, 'title' and
-- 'titlestring' show the agent status (a Nerd Font icon) and the agent's task, the title the
-- agent sets on its terminal. The Claude-like fake sets its title as Claude Code 2.1.337 does
-- (`✳ Claude Code`, then `◐ <task>` while it works on a prompt: FAKE_AGENT_TITLE), and the case
-- runs Claude's status hooks as Claude runs them (e.claude_hook). The Codex-like fake, like Codex,
-- sets no title: the task reads `codex · <project folder>`. The glyphs are spelled by codepoint.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

-- The default icons, by codepoint (selene knows no `\u{…}` escape).
local HAND, CHECK, HOURGLASS = vim.fn.nr2char(0xF256), vim.fn.nr2char(0xF058), vim.fn.nr2char(0xF252)
local SLEEP, ROBOT = vim.fn.nr2char(0xF04B2), vim.fn.nr2char(0xF06A9)

local T = MiniTest.new_set()

-- No screen check within a case (an hour): a status a hook reported stays while the fake's
-- screen shows otherwise.
local TITLE_CONFIG = { title = { enabled = true }, status = { screen_check_ms = 3600 * 1000 } }

local claude, child = e.new_set({
  claude = true,
  config = TITLE_CONFIG,
  agent_env = { FAKE_AGENT_WORK = "work", FAKE_AGENT_TITLE = "Fix login bug" },
})
T["Claude Code"] = claude

---The title as the terminal gets it: 'title' and 'titlestring' as Neovim evaluates it.
---@param c? table the child (default the set's)
---@return { [1]: boolean, [2]: string }
local function title(c)
  return (c or child).lua([[
    return { vim.o.title, vim.api.nvim_eval_statusline(vim.o.titlestring, {}).str }
  ]])
end

---Wait until the title shows `want`; fail with what it shows.
---@param want string
---@param c? table the child (default the set's)
local function wait_title(want, c)
  local got
  if not h.wait(function()
    got = title(c)
    return got[1] and got[2] == want
  end, e.TIMEOUT) then
    error(("the title is %s, not %q"):format(vim.inspect(got), want), 2)
  end
end

local OK = { code = 0, stdout = "", stderr = "" }

---Submit `work` through duet: the fake works on it and sets its title `◐ Fix login bug`.
---@param c? table the child (default the set's)
local function work(c)
  c = c or child
  e.cmd(c, "Duet send work")
  e.wait_for_event(c, "working")
  if
    not h.wait(function()
      return c.lua("return vim.b[require('duet.status').current().buf].term_title") == "◐ Fix login bug"
    end, e.TIMEOUT)
  then
    error("the agent set no title", 2)
  end
end

-- Criterion 1
claude["busy, needs you and done show their icon and the agent's task"] = function()
  e.open_claude(child)
  wait_title(ROBOT .. " Claude Code")
  work()
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "work" }), OK)
  wait_title(HOURGLASS .. " Fix login bug")
  eq(title(), { true, HOURGLASS .. " Fix login bug" })
  eq(
    e.claude_hook(
      child,
      "Notification",
      { notification_type = "permission_prompt", message = "Claude needs your permission" }
    ),
    OK
  )
  wait_title(HAND .. " Fix login bug")
  -- Hidden: the done stays done.
  e.cmd(child, "Duet close")
  eq(e.claude_hook(child, "Stop", { stop_hook_active = false }), OK)
  wait_title(CHECK .. " Fix login bug")
end

-- Criterion 2
claude["of two sessions, the title shows the one that needs you"] = function()
  e.open_claude(child)
  local first = e.session(child).id
  -- Tab 2: another project.
  e.cmd(child, "tabnew")
  e.cmd(child, "tcd " .. vim.fn.fnameescape(e.git_repo(child, "other")))
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready", 2)
  local second = e.session(child).id
  eq(first ~= second, true)
  work()
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "work" }, second), OK)
  eq(
    e.claude_hook(
      child,
      "Notification",
      { notification_type = "permission_prompt", message = "Claude needs your permission" },
      first
    ),
    OK
  )
  -- The first session's agent has no task yet: `✳ Claude Code`.
  wait_title(HAND .. " Claude Code")
  -- Both busy: the one whose status changed last.
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "again" }, first), OK)
  wait_title(HOURGLASS .. " Claude Code")
  eq(
    e.claude_hook(
      child,
      "Notification",
      { notification_type = "permission_prompt", message = "Claude needs your permission" },
      second
    ),
    OK
  )
  wait_title(HAND .. " Fix login bug")
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "work" }, second), OK)
  wait_title(HOURGLASS .. " Fix login bug")
end

-- Criterion 4, 5
claude["a custom icon; the task cut with … to title.width, the icon's two cells counted"] = function()
  -- The set's options, the Claude-like fake's command among them, with these over them.
  child.lua(
    [[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, ...))
  ]],
    { { title = { width = 12, icons = { done = "✅" } } } }
  )
  e.open_claude(child)
  work()
  e.cmd(child, "Duet close")
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "work" }), OK)
  eq(e.claude_hook(child, "Stop", { stop_hook_active = false }), OK)
  wait_title("✅ Fix logi…")
  eq(child.lua("return vim.fn.strdisplaywidth(vim.api.nvim_eval_statusline(vim.o.titlestring, {}).str)"), 12)
end

-- Criterion 6
claude["the user's 'title' and 'titlestring' come back once every session is gone"] = function()
  child.lua([[
    vim.o.title = false
    vim.o.titlestring = "%t - mine"
  ]])
  e.open_claude(child)
  wait_title(ROBOT .. " Claude Code")
  e.normal_mode(child)
  e.cmd(child, "Duet! close")
  if not h.wait(function()
    return child.lua("return vim.o.titlestring") == "%t - mine"
  end, e.TIMEOUT) then
    error("the title did not come back: " .. vim.inspect(title()))
  end
  eq(child.lua("return { vim.o.title, vim.o.titlestring }"), { false, "%t - mine" })
end

-- Criterion 7
claude["a done shown while Neovim has no focus shows done; idle once it has focus again"] = function()
  e.open_claude(child)
  work()
  eq(e.claude_hook(child, "UserPromptSubmit", { prompt = "work" }), OK)
  wait_title(HOURGLASS .. " Fix login bug")
  e.focus(child, false)
  eq(e.claude_hook(child, "Stop", { stop_hook_active = false }), OK)
  wait_title(CHECK .. " Fix login bug")
  eq(e.session(child).visible, true)
  e.focus(child, true)
  wait_title(SLEEP .. " Fix login bug")
end

-- Criterion 3: Codex sets no title of its own. A send makes it busy; once its screen shows no
-- work (two reads, 200 ms apart), it is idle.
local codex, codex_child = e.new_set({
  codex = true,
  config = { title = { enabled = true }, status = { screen_check_ms = 200 } },
})
T["Codex"] = codex

codex["an agent that sets no title: the agent and the project folder"] = function()
  e.open_codex(codex_child)
  local folder = vim.fs.basename(codex_child.project)
  wait_title(ROBOT .. " codex · " .. folder, codex_child)
  e.cmd(codex_child, "Duet close")
  e.cmd(codex_child, "Duet send hello")
  eq(e.wait_for_prompts(codex_child, 1), { "hello" })
  wait_title(SLEEP .. " codex · " .. folder, codex_child)
end

-- Criterion 6: off by default.
local off, off_child = e.new_set()
T["off"] = off

off["title.enabled = false: 'title' and 'titlestring' are never touched"] = function()
  off_child.lua([[
    vim.o.title = false
    vim.o.titlestring = "%t - mine"
  ]])
  e.open_agent(off_child, "hello")
  e.wait_for_terminal(off_child, "hello")
  h.settle(1500)
  eq(
    off_child.lua("return { vim.o.title, vim.o.titlestring, package.loaded['duet.title'] ~= nil }"),
    { false, "%t - mine", false }
  )
end

return T
