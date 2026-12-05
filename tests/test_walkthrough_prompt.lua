-- Unit tests of duet.review.walkthrough.prompt (issue #343): the walkthrough protocol, its
-- prompt, and that the MCP prompt and :Duet walkthrough both give that one text.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["prompt()"] = MiniTest.new_set({
  parametrize = {
    { "a request", "Present: the last commit", "the last commit" },
    { "trimmed", "Present: this branch", "  this branch \n" },
    { "blank", "Present: the uncommitted changes", "  " },
    { "none", "Present: the uncommitted changes" },
  },
})

T["prompt()"]["is the protocol, a blank line and the request"] = function(_, request, what)
  local got = child.lua(
    [[
    local p = require("duet.review.walkthrough.prompt")
    return { p.text(), p.prompt(...) }
  ]],
    { what }
  )
  eq(got[2], got[1] .. "\n\n" .. request)
end

T["text() holds every rule of the protocol"] = function()
  local text = child.lua_get([[require("duet.review.walkthrough.prompt").text()]])
  for _, needle in ipairs({
    "Read the diff first",
    "never from memory",
    "Overview",
    "one concern each",
    '"skim", last',
    'with a `reason` (e.g. "generated"',
    "a short `reason` (a few words on why it needs care",
    "the core or riskiest group first",
    "Tests come first",
    "Say why the order is what it is",
    "2 to 5 sentences",
    "markdown diagram",
    "(a context step)",
    "new side only",
    "Call `walkthrough` on the diff you present",
    '`base` "HEAD~1" for the last commit',
    "`staged` for the staged ones",
    "with `show`",
  }) do
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, true })
  end
end

T["the MCP prompt and :Duet walkthrough send the one protocol text"] = function()
  local got = child.lua([[
    local p = require("duet.review.walkthrough.prompt")
    local broker = require("duet.broker")
    local sent = {}
    _G.h.fake_agent({ name = "mcp", cmd = { "true" }, capabilities = { mcp = true, plan_hook = false, system_prompt = false } })
    require("duet").setup({ agent = "mcp" })
    package.loaded["duet.send"] = {
      send = function(text)
        sent[#sent + 1] = text
        return true
      end,
    }
    vim.cmd("Duet walkthrough the last commit")
    return {
      prompt = broker.get_prompt("walkthrough", { what = "the last commit" }),
      default = broker.get_prompt("walkthrough", vim.NIL),
      sent = sent,
      want = p.prompt("the last commit"),
      want_default = p.prompt(),
    }
  ]])
  eq(got.prompt, got.want)
  eq(got.default, got.want_default)
  eq(got.sent, { got.want })
end

T["the protocol is written in one place"] = function()
  -- A sentence of the protocol appears in no other file of the plugin.
  local hits = vim.fn.systemlist({
    "git",
    "grep",
    "--untracked",
    "-l",
    "the core or riskiest group first",
    "--",
    "lua",
    "bridge",
    "plugin",
  })
  eq(hits, { "lua/duet/review/walkthrough/prompt.lua" })
end

T["complete() offers the usual requests, from the word being completed"] = function()
  local got = child.lua([[
    local p = require("duet.review.walkthrough.prompt")
    return {
      p.complete("th", {}),
      p.complete("this", {}),
      p.complete("l", { "the" }),
      p.complete("", { "the" }),
      p.complete("x", { "the" }),
    }
  ]])
  eq(got, {
    { "the uncommitted changes", "the staged changes", "the last commit", "this branch" },
    { "this branch" },
    { "last commit" },
    { "uncommitted changes", "staged changes", "last commit" },
    {},
  })
end

return T
