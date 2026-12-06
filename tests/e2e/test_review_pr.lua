-- Acceptance tests of the review-pr protocol (issue #397): the MCP prompt `review-pr` through the
-- real bridge, `:Duet review-pr [what]` sending the protocol to the agent (the Claude-like fake,
-- which has MCP; the generic fake, which has not), the skill in the session's plugin dir, and the
-- system prompt's part.
--
-- The manual criterion (the real Claude Code on three scratch PRs) needs the real CLI: see
-- "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

-- The protocol as the plugin has it (the one source the prompt, the command and the skill use).
local PROTOCOL = dofile("lua/duet/review/review_pr.lua").text()
local DEFAULT = "the current branch against the default one"

local T = MiniTest.new_set()

local claude_set, child = e.new_set({ claude = true })
T["with MCP"] = claude_set

claude_set["the prompt review-pr and its argument; prompts/get gives the protocol with the request"] = function()
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()

  -- Claude Code has the protocol as a skill, so its session's listing leaves the prompt out
  -- (#441: tests/e2e/test_prompt_skills.lua); the broker's own listing has it.
  bridge:request(1, "prompts/list")
  for _, prompt in ipairs(bridge:wait_response(1).result.prompts) do
    eq(prompt.name ~= "review-pr", true)
  end
  local listed = {}
  for _, prompt in ipairs(child.lua_get("require('duet.broker').list_prompts()")) do
    listed[prompt.name] = prompt.arguments or {}
  end
  eq(listed["review-pr"], {
    {
      name = "what",
      description = 'What to review: "PR 123", a URL or a branch (default: the current branch against the default one).',
      required = false,
    },
  })

  bridge:request(2, "prompts/get", { name = "review-pr", arguments = { what = "PR 42" } })
  eq(bridge:wait_response(2).result.messages, {
    { role = "user", content = { type = "text", text = PROTOCOL .. "\n\nReview: PR 42" } },
  })
  bridge:request(3, "prompts/get", { name = "review-pr" })
  eq(bridge:wait_response(3).result.messages[1].content.text, PROTOCOL .. "\n\nReview: " .. DEFAULT)
  bridge:assert_clean()
end

claude_set[":Duet review-pr PR 42 sends one prompt: the protocol and the request"] = function()
  e.open_claude(child)
  e.cmd(child, "Duet review-pr PR 42")
  eq(e.wait_for_prompts(child, 1), { PROTOCOL .. "\n\nReview: PR 42" })
  -- With !, it is only pasted: the input box holds it, nothing more is submitted.
  e.cmd(child, "Duet! review-pr branch feat/x")
  e.wait_for_terminal(child, "Pasted text")
  eq(#e.prompts(child), 1)
  -- Completion offers the listed requests.
  eq(
    child.fn.getcompletion("Duet review-pr ", "cmdline"),
    { "the current branch against the default one", "PR ", "branch " }
  )
  eq(child.fn.getcompletion("Duet review-pr the c", "cmdline"), { "current branch against the default one" })
  eq(child.fn.getcompletion("Duet review-", "cmdline"), { "review-pr" })
end

claude_set["the session's plugin dir holds the review-pr skill next to walkthrough"] = function()
  e.open_claude(child)
  local info = e.wait_for_info(child)
  local plugin = info.args[vim.fn.index(info.args, "--plugin-dir") + 2]
  eq(vim.fn.filereadable(plugin .. "/skills/walkthrough/SKILL.md"), 1)
  local skill = vim.fn.readfile(plugin .. "/skills/review-pr/SKILL.md")
  eq({ skill[1], skill[2], skill[4], skill[5] }, { "---", 'name: "review-pr"', "---", "" })
  eq(vim.startswith(skill[3], 'description: "Review a pull request with the user in their editor'), true)
  eq(skill[3]:find("Use it when the user asks to review a PR, a branch or a teammate's change.", 1, true) ~= nil, true)
  local body = table.concat(vim.list_slice(skill, 6), "\n")
  eq(body, PROTOCOL .. "\n\nReview what I asked about; when I named nothing, " .. DEFAULT .. ".")
end

claude_set["the system prompt says review-pr reviews someone else's PR and never edits its code"] = function()
  e.open_claude(child)
  local info = e.wait_for_info(child)
  local prompt = info.args[vim.fn.index(info.args, "--append-system-prompt") + 2]
  eq(
    prompt:find(
      "follow the `review-pr` protocol when you have it (the user sends it, or a skill of that name): a "
        .. "walkthrough ordered by risk "
        .. 'with `purpose` "review". The code is someone else\'s: never edit it, and post a review only once '
        .. "the user has approved its draft.",
      1,
      true
    ) ~= nil,
    true
  )
end

local plain_set, plain = e.new_set()
T["without MCP"] = plain_set

plain_set[":Duet review-pr fails for an agent without MCP, and sends nothing"] = function()
  e.cmd(plain, "Duet review-pr PR 42")
  local notes = e.notes(plain)
  eq(notes[#notes].msg, "[duet] review-pr: fake cannot show a walkthrough: duet gives it no MCP tools")
  eq(notes[#notes].level, vim.log.levels.ERROR)
  -- No agent was started for it.
  eq(e.session(plain), nil)
end

return T
