-- duet.review.conversation: the prompts of a review's side conversation (issue #749), pure. The
-- conversation itself is tested through the review's keys (tests/e2e/test_review_ask.lua).

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local conversation = require("duet.review.conversation")

local T = MiniTest.new_set()

T["question_text()"] = MiniTest.new_set({
  parametrize = {
    { "a line", { place = "a.lua:2 (+)", lines = { "x" }, text = "why?" }, "About a.lua:2 (+):\n> x\n\nwhy?" },
    {
      "a range, a blank line and an indented one",
      { place = "a.lua:2-4 (-)", lines = { "x", "", "\ty" }, text = "why?\nand how?" },
      "About a.lua:2-4 (-):\n> x\n>\n> \ty\n\nwhy?\nand how?",
    },
    { "a file", { place = "!a (file-level)", lines = {}, text = "why?" }, "About !a (file-level):\n\nwhy?" },
  },
})

T["question_text()"]["quotes the lines"] = function(_, question, expected)
  eq(conversation.question_text(question), expected)
end

T["first_prompt()"] = MiniTest.new_set({
  parametrize = {
    { "a description", "Renamed b.\n\nMore.\n", "\n\nThe description of the review:\nRenamed b.\n\nMore." },
    { "none", "", "" },
    { "a blank one", " \n", "" },
  },
})

T["first_prompt()"]["has the introduction, what is reviewed and the question"] = function(_, description, expected)
  local question = { place = "a.lua:2 (+)", lines = { "x" }, text = "why?" }
  eq(
    conversation.first_prompt(question, "main...HEAD (2 commits)", description),
    conversation.INTRO
      .. "\n\nUnder review: main...HEAD (2 commits)"
      .. expected
      .. "\n\n"
      .. conversation.question_text(question)
  )
end

return T
