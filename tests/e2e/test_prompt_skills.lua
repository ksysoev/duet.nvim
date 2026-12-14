-- Acceptance tests of #441: the MCP bridge lists, for a session whose agent was given skills,
-- only the prompts that have no skill of the same name (Claude Code would list both, as
-- `/duet:<name>` and `/duet:<name> (MCP)`); `prompts/get` of a hidden one still works. Codex
-- (no skills) and a Claude Code session with `skills = false` list both.
--
-- Criterion 1 (what the real Claude Code's slash menu lists) needs the real CLI: see "Manual
-- E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

-- The protocol as the plugin has it.
local WALKTHROUGH = dofile("lua/duet/review/walkthrough/prompt.lua").text()

local T = MiniTest.new_set()

---The names `prompts/list` gives, through the real bridge of the current session.
---@param bridge table
---@return string[]
local function listed(bridge)
  bridge:request(1, "prompts/list")
  return vim.tbl_map(function(prompt)
    return prompt.name
  end, bridge:wait_response(1).result.prompts)
end

---The text `prompts/get` of `walkthrough` gives, through the real bridge.
---@param bridge table
---@return string
local function walkthrough(bridge)
  bridge:request(2, "prompts/get", { name = "walkthrough", arguments = { what = "the last commit" } })
  return bridge:wait_response(2).result.messages[1].content.text
end

local claude, claude_child = e.new_set({ claude = true })
T["an agent with skills"] = claude

claude["prompts/list leaves out the prompts it has as skills; prompts/get still runs them"] = function()
  local child = claude_child
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  eq(listed(bridge), { "review" })
  eq(walkthrough(bridge), WALKTHROUGH .. "\n\nPresent: the last commit")
  -- No review-pr prompt any more, nor a skill of that name in the session's plugin.
  bridge:request(3, "prompts/get", { name = "review-pr", arguments = { what = "PR 7" } })
  eq(bridge:wait_response(3).error.message, "broker: unknown prompt: review-pr")
  eq(vim.fn.isdirectory(e.session(child).run_dir .. "/plugin/skills/review-pr"), 0)
  bridge:assert_clean()
end

local no_skills, no_skills_child = e.new_set({ claude = true, config = { skills = false } })
T["an agent with skills, skills = false"] = no_skills

no_skills["prompts/list lists both prompts"] = function()
  local child = no_skills_child
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  eq(listed(bridge), { "review", "walkthrough" })
  eq(walkthrough(bridge), WALKTHROUGH .. "\n\nPresent: the last commit")
  bridge:assert_clean()
end

local codex, codex_child = e.new_set({ codex = true })
T["an agent without skills"] = codex

codex["prompts/list lists both prompts"] = function()
  local child = codex_child
  e.open_codex(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  eq(listed(bridge), { "review", "walkthrough" })
  -- The listing is the broker's whole one, arguments included.
  eq(bridge:response(1).result.prompts, child.lua_get("require('duet.broker').list_prompts()"))
  eq(walkthrough(bridge), WALKTHROUGH .. "\n\nPresent: the last commit")
  bridge:assert_clean()
end

return T
