-- Unit tests of duet.review.deliver's texts (issue #25): the prompt and the answer a batch of
-- annotations goes out as, with the instructions to answer its questions. The sends themselves
-- are covered by tests/e2e/test_review_session.lua and tests/e2e/test_request_review.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local function deliver()
  return require("duet.review.deliver")
end

local function config()
  return require("duet.config")
end

local TEXT = "## a.lua:2 (+)\nrename B\n\n## a.lua:3 (+)\nwhy this??\n"
local MIXED = { { text = "rename B" }, { text = "why this??" } }
local CHANGES = { { text = "rename B" }, { text = "drop C" } }
-- The agents a prompt goes to: the block needs `show`, an MCP tool.
local MCP = { capabilities = { mcp = true, plan_hook = false, system_prompt = false } }
local NO_MCP = { capabilities = { mcp = false, plan_hook = false, system_prompt = false } }

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

local cases = {
  {
    name = "a mixed batch: header, the block once, the text",
    annotations = MIXED,
    want = function(c)
      return c.review.header .. "\n\n" .. c.review.questions.instructions .. "\n\n" .. TEXT
    end,
    want_answer = function(c)
      return c.review.questions.instructions .. "\n\n" .. TEXT
    end,
  },
  {
    name = "change requests only: no block",
    annotations = CHANGES,
    want = function(c)
      return c.review.header .. "\n\n" .. TEXT
    end,
    want_answer = function()
      return TEXT
    end,
  },
  {
    name = "instructions off",
    config = { review = { questions = { instructions = "" } } },
    annotations = MIXED,
    want = function(c)
      return c.review.header .. "\n\n" .. TEXT
    end,
    want_answer = function()
      return TEXT
    end,
  },
  {
    name = "no header: the block, then the text",
    config = { review = { header = "", questions = { instructions = "Answer first." } } },
    annotations = MIXED,
    want = function()
      return "Answer first.\n\n" .. TEXT
    end,
    want_answer = function()
      return "Answer first.\n\n" .. TEXT
    end,
  },
  {
    name = "the rules come from review.questions",
    config = { review = { questions = { contains = {}, starts_with = { "rename" } } } },
    annotations = CHANGES,
    want = function(c)
      return c.review.header .. "\n\n" .. c.review.questions.instructions .. "\n\n" .. TEXT
    end,
    want_answer = function(c)
      return c.review.questions.instructions .. "\n\n" .. TEXT
    end,
  },
  {
    name = "without annotations: no block",
    want = function(c)
      return c.review.header .. "\n\n" .. TEXT
    end,
  },
  {
    name = "an agent without MCP (no show): no block",
    annotations = MIXED,
    agent = NO_MCP,
    want = function(c)
      return c.review.header .. "\n\n" .. TEXT
    end,
  },
  {
    name = "no agent: no block",
    annotations = MIXED,
    agent = false,
    want = function(c)
      return c.review.header .. "\n\n" .. TEXT
    end,
  },
}

T["review_prompt()"] = MiniTest.new_set()
T["with_questions()"] = MiniTest.new_set()

for _, case in ipairs(cases) do
  T["review_prompt()"][case.name] = function()
    eq(config().setup(case.config or {}), true)
    local agent = case.agent == nil and MCP or case.agent or nil
    ---@diagnostic disable-next-line: param-type-mismatch -- a stand-in: review_prompt() reads only its capabilities
    eq(deliver().review_prompt(TEXT, case.annotations, agent), case.want(config().get()))
  end
  if case.want_answer then
    T["with_questions()"][case.name] = function()
      eq(config().setup(case.config or {}), true)
      eq(deliver().with_questions(TEXT, case.annotations), case.want_answer(config().get()))
    end
  end
end

return T
