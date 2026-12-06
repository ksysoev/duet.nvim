-- Acceptance tests of the walkthrough protocol (issue #343): the MCP prompt `walkthrough`
-- through the real bridge, `:Duet walkthrough [what]` sending the protocol to the agent (the
-- Claude-like fake, which has MCP; the generic fake, which has not), and the offer rule of the
-- system prompt.
--
-- Criterion 6 (Claude Code offers a walkthrough after a multi-file change, and
-- /duet:walkthrough makes it call `walkthrough`) needs the real CLI: see "Manual E2E" in
-- the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

-- The protocol as the plugin has it (the one source the prompt and the command use).
local PROTOCOL = dofile("lua/duet/review/walkthrough/prompt.lua").text()

local T = MiniTest.new_set()

local claude_set, child = e.new_set({ claude = true })
T["with MCP"] = claude_set

claude_set["the prompt walkthrough and its argument; prompts/get gives the protocol with the request"] = function()
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()

  -- Claude Code has the protocol as a skill, so its session's listing leaves the prompt out
  -- (#441: tests/e2e/test_prompt_skills.lua); the broker's own listing has it.
  bridge:request(1, "prompts/list")
  for _, prompt in ipairs(bridge:wait_response(1).result.prompts) do
    eq(prompt.name ~= "walkthrough", true)
  end
  local listed = {}
  for _, prompt in ipairs(child.lua_get("require('duet.broker').list_prompts()")) do
    listed[prompt.name] = prompt.arguments or {}
  end
  eq(listed.walkthrough, {
    {
      name = "what",
      description = 'What to present, e.g. "the last commit" (default: the uncommitted changes).',
      required = false,
    },
  })

  bridge:request(2, "prompts/get", { name = "walkthrough", arguments = { what = "the last commit" } })
  eq(bridge:wait_response(2).result.messages, {
    { role = "user", content = { type = "text", text = PROTOCOL .. "\n\nPresent: the last commit" } },
  })
  bridge:request(3, "prompts/get", { name = "walkthrough" })
  eq(bridge:wait_response(3).result.messages[1].content.text, PROTOCOL .. "\n\nPresent: the uncommitted changes")
  bridge:assert_clean()
end

claude_set[":Duet walkthrough the last commit sends one prompt: the protocol and the request"] = function()
  e.open_claude(child)
  e.cmd(child, "Duet walkthrough the last commit")
  eq(e.wait_for_prompts(child, 1), { PROTOCOL .. "\n\nPresent: the last commit" })
  -- With !, it is only pasted: the input box holds it, nothing more is submitted.
  e.cmd(child, "Duet! walkthrough this branch")
  e.wait_for_terminal(child, "Pasted text")
  eq(#e.prompts(child), 1)
  -- Completion offers the usual requests.
  eq(child.fn.getcompletion("Duet walkthrough this", "cmdline"), { "this branch" })
  eq(child.fn.getcompletion("Duet walkthrough the l", "cmdline"), { "last commit" })
end

claude_set["the system prompt tells the agent to offer a walkthrough, never to open one unasked"] = function()
  e.open_claude(child)
  local info = e.wait_for_info(child)
  local prompt = info.args[vim.fn.index(info.args, "--append-system-prompt") + 2]
  eq(
    prompt:find(
      [[When you have finished a change to two or more files, end your reply with one line that offers a walkthrough, such as "Want a walkthrough of these changes?"; never call `walkthrough` unasked.]],
      1,
      true
    ) ~= nil,
    true
  )
end

local plain_set, plain = e.new_set()
T["without MCP"] = plain_set

plain_set[":Duet walkthrough fails for an agent without MCP, and sends nothing"] = function()
  e.cmd(plain, "Duet walkthrough the last commit")
  local notes = e.notes(plain)
  eq(notes[#notes].msg, "[duet] walkthrough: fake cannot show a walkthrough: duet gives it no MCP tools")
  eq(notes[#notes].level, vim.log.levels.ERROR)
  -- No agent was started for it.
  eq(e.session(plain), nil)
end

return T
