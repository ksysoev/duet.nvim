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
    {
      "where the review is",
      {
        place = "a.lua:2 (+)",
        lines = { "x" },
        text = "why?",
        context = { label = "step 1.1", name = "step 1.1", lines = { "Note.", "", "More." } },
      },
      "About a.lua:2 (+):\n> x\n\nThe review is at step 1.1:\n> Note.\n>\n> More.\n\nwhy?",
    },
    {
      "where the review is, without a text",
      {
        place = "a.lua:2 (+)",
        lines = { "x" },
        text = "why?",
        context = { label = "step 1.1", name = "step 1.1", lines = {} },
      },
      "About a.lua:2 (+):\n> x\n\nThe review is at step 1.1.\n\nwhy?",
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

T["first_prompt()"]["says where the whole text is, before the description"] = function(_, description)
  local question = { place = "plan.md:2 ( )", lines = { "x" }, text = "why?" }
  local prompt = conversation.first_prompt(question, "document: plan.md", description, "It is in /run/plan.md")
  local start = conversation.INTRO .. "\n\nUnder review: document: plan.md\n\nIt is in /run/plan.md\n\n"
  eq(prompt:sub(1, #start), start)
end

T["first_prompt()"]["starts with the introduction given"] = function(_, description)
  local question = { place = "a.lua:2 (+)", lines = { "x" }, text = "why?" }
  local intro = conversation.fork_intro(true)
  local prompt = conversation.first_prompt(question, "x", description, nil, intro)
  eq(prompt:sub(1, #intro + 19), intro .. "\n\nUnder review: x\n\n")
end

T["fork_intro()"] = MiniTest.new_set({ parametrize = { { true }, { false } } })

T["fork_intro()"]["says what the main session does, and to leave its call alone"] = function(waits)
  local intro = conversation.fork_intro(waits)
  eq(intro:find("The main session is still running", 1, true) ~= nil, true)
  eq(intro:find(" and waits for the user's review", 1, true) ~= nil, waits)
  eq(intro:find("A tool call shown as interrupted belongs to it: never run it again.", 1, true) ~= nil, true)
end

T["copy_name()"] = MiniTest.new_set({
  parametrize = {
    { "plan.md", "plan.md" },
    { "docs/my plan (v2).md", "my_plan__v2_.md" },
    { "/abs/dir/", "dir" },
    { "..", "document" },
    { "/", "document" },
    { ".env", "env" },
    { "…", "___" },
    { ("x"):rep(300) .. ".md", ("x"):rep(97) .. ".md" },
  },
})

T["copy_name()"]["is a safe file name"] = function(title, expected)
  eq(conversation.copy_name(title), expected)
end

return T
