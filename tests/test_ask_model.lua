-- Unit tests of duet.ask.model: the tool's input (parse()) and the result's text (text()).

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local model = require("duet.ask.model")

---A question of the call, with `fields` over a valid one.
---@param fields? table
---@return table
local function q(fields)
  return vim.tbl_extend("force", {
    question = "Which one?",
    header = "Pick",
    options = { { label = "A" }, { label = "B" } },
  }, fields or {})
end

-- parse() ------------------------------------------------------------------------------------

T["parse()"] = MiniTest.new_set()

local parse_errors = {
  { name = "no arguments", args = nil, err = "ask_user: questions must be a list of 1 to 4 questions (got none)" },
  { name = "JSON null", args = vim.NIL, err = "ask_user: questions must be a list of 1 to 4 questions (got none)" },
  {
    name = "no questions",
    args = { questions = {} },
    err = "ask_user: questions must be a list of 1 to 4 questions (got 0)",
  },
  {
    name = "more than 4",
    args = {
      questions = {
        q({ question = "1" }),
        q({ question = "2" }),
        q({ question = "3" }),
        q({ question = "4" }),
        q({ question = "5" }),
      },
    },
    err = "ask_user: questions must be a list of 1 to 4 questions (got 5)",
  },
  {
    name = "not a list",
    args = { questions = "which?" },
    err = "ask_user: questions must be a list of 1 to 4 questions (got string)",
  },
  {
    name = "a question not an object",
    args = { questions = { "which?" } },
    err = "ask_user: questions[1] must be an object with a question, a header and options",
  },
  {
    name = "an empty question",
    args = { questions = { q({ question = " " }) } },
    err = "ask_user: questions[1].question must be a non-empty string",
  },
  {
    name = "no header",
    args = { questions = { q({ header = vim.NIL }) } },
    err = "ask_user: questions[1].header must be a non-empty string",
  },
  {
    name = "one option",
    args = { questions = { q({ question = "x" }), q({ options = { { label = "A" } } }) } },
    err = "ask_user: questions[2].options must be a list of 2 to 4 options (got 1)",
  },
  {
    name = "five options",
    args = {
      questions = {
        q({ options = { { label = "1" }, { label = "2" }, { label = "3" }, { label = "4" }, { label = "5" } } }),
      },
    },
    err = "ask_user: questions[1].options must be a list of 2 to 4 options (got 5)",
  },
  {
    name = "no options",
    args = { questions = { q({ options = vim.NIL }) } },
    err = "ask_user: questions[1].options must be a list of 2 to 4 options (got none)",
  },
  {
    name = "an option without a label",
    args = { questions = { q({ options = { { label = "A" }, { label = "B" }, { description = "c" } } }) } },
    err = "ask_user: questions[1].options[3].label must be a non-empty string",
  },
  {
    name = "an option not an object",
    args = { questions = { q({ options = { "A", "B" } }) } },
    err = "ask_user: questions[1].options[1] must be an object with a label",
  },
  {
    name = "a description not a string",
    args = { questions = { q({ options = { { label = "A", description = 1 }, { label = "B" } } }) } },
    err = "ask_user: questions[1].options[1].description must be a string",
  },
  {
    name = "a label twice",
    args = { questions = { q({ options = { { label = "A" }, { label = "A" } } }) } },
    err = 'ask_user: questions[1].options[2].label "A" is the label of another option',
  },
  {
    name = "a question twice",
    args = { questions = { q(), q() } },
    err = "ask_user: questions[2].question is the text of another question",
  },
  {
    name = "multi_select not a boolean",
    args = { questions = { q({ multi_select = "yes" }) } },
    err = "ask_user: questions[1].multi_select must be a boolean",
  },
}

for _, case in ipairs(parse_errors) do
  T["parse()"][case.name] = function()
    eq({ model.parse("ask_user", case.args) }, { nil, case.err })
  end
end

T["parse()"]["a valid call: null and empty descriptions as missing, multi_select false by default, CRLF as LF"] = function()
  local got = model.parse("ask_user", {
    questions = {
      q({
        question = "Which\r\nauth?",
        options = { { label = "JWT", description = "tokens" }, { label = "Session", description = vim.NIL } },
      }),
      q({
        question = "Which DBs?",
        header = "DB",
        multi_select = true,
        options = { { label = "pg", description = "" }, { label = "sqlite" } },
      }),
    },
  })
  eq(got, {
    {
      question = "Which\nauth?",
      header = "Pick",
      options = { { label = "JWT", description = "tokens" }, { label = "Session" } },
      multi_select = false,
    },
    {
      question = "Which DBs?",
      header = "DB",
      options = { { label = "pg" }, { label = "sqlite" } },
      multi_select = true,
    },
  })
end

-- text() -------------------------------------------------------------------------------------

T["text()"] = MiniTest.new_set()

local questions = {
  { question = "Which\nauth?", header = "Auth", options = {}, multi_select = false },
  { question = "Which DBs?", header = "DB", options = {}, multi_select = true },
}

local text_cases = {
  {
    name = "a label and labels",
    answers = { { labels = { "JWT" } }, { labels = { "pg", "sqlite" } } },
    want = "Which auth? → JWT\nWhich DBs? → pg, sqlite",
  },
  {
    name = "a typed answer on one line",
    answers = { { text = "neither,\nuse OAuth" }, { labels = { "pg" } } },
    want = "Which auth? → neither, use OAuth\nWhich DBs? → pg",
  },
  { name = "dismissed", answers = nil, want = "The user dismissed the question." },
}

for _, case in ipairs(text_cases) do
  T["text()"][case.name] = function()
    eq(model.text(questions, case.answers), case.want)
  end
end

return T
