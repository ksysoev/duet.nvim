---@brief The agent's questions and the user's answers (pure). A call asks 1 to 4 questions,
--- each with a `question`, a short `header`, 2 to 4 options (a `label` and an optional
--- `description`) and whether several options may be picked (`multi_select`), as Claude Code's
--- AskUserQuestion does; free text is always an answer too. The answer of each question is the
--- labels picked or the text typed; the whole call may be dismissed (no answers). M.parse() reads
--- the MCP tool's snake_case input; M.text() writes the tool's result. See |duet-tools-ask_user|.

local M = {}

---@class duet.ask.Option
---@field label string
---@field description? string

---@class duet.ask.Question
---@field question string the question's text; unique within a call (the answers are keyed by it)
---@field header string a short label, the popup's title
---@field options duet.ask.Option[] 2 to 4, their labels unique within the question
---@field multi_select boolean several options may be picked

---The answer of one question: the labels picked (in the options' order), or the text typed.
---Exactly one of them is set.
---@class duet.ask.Answer
---@field labels? string[]
---@field text? string

-- The most questions a call asks.
M.MAX_QUESTIONS = 4
-- The fewest and the most options a question has.
M.MIN_OPTIONS = 2
M.MAX_OPTIONS = 4

-- The result of a dismissed call.
M.DISMISSED = "The user dismissed the question."

---`value`, with JSON null (vim.NIL) as missing.
---@param value any
---@return any
local function arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

---Whether `value` is a list (an empty table counts: a JSON []).
---@param value any
---@return boolean
local function is_list(value)
  return type(value) == "table" and (next(value) == nil or vim.islist(value))
end

---`text` with its line ends as "\n".
---@param text string
---@return string
local function normalise(text)
  return (text:gsub("\r\n?", "\n"))
end

---A non-empty string field `name` of `item`, or nil and the error.
---@param prefix string the error's prefix: "<tool>: <path>"
---@param item table
---@param name string
---@return string|nil value
---@return string|nil err
local function text_field(prefix, item, name)
  local value = arg(item[name])
  if type(value) ~= "string" or vim.trim(value) == "" then
    return nil, ("%s.%s must be a non-empty string"):format(prefix, name)
  end
  return normalise(value)
end

---The option `i` of a question, or nil and the error.
---@param prefix string "<tool>: questions[<n>].options"
---@param i integer
---@param item any
---@return duet.ask.Option|nil option
---@return string|nil err
local function parse_option(prefix, i, item)
  local path = ("%s[%d]"):format(prefix, i)
  item = arg(item)
  if type(item) ~= "table" or is_list(item) then
    return nil, ("%s must be an object with a label"):format(path)
  end
  local label, err = text_field(path, item, "label")
  if not label then
    return nil, err
  end
  local description = arg(item.description)
  if description ~= nil and type(description) ~= "string" then
    return nil, ("%s.description must be a string"):format(path)
  end
  if description == "" then
    description = nil
  end
  return { label = label, description = description and normalise(description) or nil }
end

---The question `i` of a call, or nil and the error.
---@param tool string
---@param i integer
---@param item any
---@return duet.ask.Question|nil question
---@return string|nil err
local function parse_question(tool, i, item)
  local path = ("%s: questions[%d]"):format(tool, i)
  item = arg(item)
  if type(item) ~= "table" or is_list(item) then
    return nil, ("%s must be an object with a question, a header and options"):format(path)
  end
  local question, question_err = text_field(path, item, "question")
  if not question then
    return nil, question_err
  end
  local header, header_err = text_field(path, item, "header")
  if not header then
    return nil, header_err
  end
  local list = arg(item.options)
  if not is_list(list) or #list < M.MIN_OPTIONS or #list > M.MAX_OPTIONS then
    local got = list == nil and "none" or is_list(list) and tostring(#list) or type(list)
    return nil,
      ("%s.options must be a list of %d to %d options (got %s)"):format(path, M.MIN_OPTIONS, M.MAX_OPTIONS, got)
  end
  local options, seen = {}, {}
  for j, option_item in ipairs(list) do
    local option, err = parse_option(path .. ".options", j, option_item)
    if not option then
      return nil, err
    end
    if seen[option.label] then
      return nil, ("%s.options[%d].label %q is the label of another option"):format(path, j, option.label)
    end
    seen[option.label] = true
    options[j] = option
  end
  local multi = arg(item.multi_select)
  if multi ~= nil and type(multi) ~= "boolean" then
    return nil, ("%s.multi_select must be a boolean"):format(path)
  end
  return { question = question, header = header, options = options, multi_select = multi == true }
end

---The questions of the tool's arguments `args` (snake_case: `questions`, each with `question`,
---`header`, `options` of `{ label, description? }` and `multi_select`), or nil and an error
---that names the problem and where it is, e.g. "ask_user: questions[2].options must be a list
---of 2 to 4 options (got 1)". JSON null is as missing, and so is an empty description.
---@param tool string the tool's name, the errors' prefix
---@param args any the call's arguments
---@return duet.ask.Question[]|nil questions
---@return string|nil err
function M.parse(tool, args)
  args = arg(args)
  if type(args) ~= "table" then
    args = {}
  end
  local list = arg(args.questions)
  if not is_list(list) or #list < 1 or #list > M.MAX_QUESTIONS then
    local got = list == nil and "none" or is_list(list) and tostring(#list) or type(list)
    return nil, ("%s: questions must be a list of 1 to %d questions (got %s)"):format(tool, M.MAX_QUESTIONS, got)
  end
  local questions, seen = {}, {}
  for i, item in ipairs(list) do
    local question, err = parse_question(tool, i, item)
    if not question then
      return nil, err
    end
    if seen[question.question] then
      return nil, ("%s: questions[%d].question is the text of another question"):format(tool, i)
    end
    seen[question.question] = true
    questions[i] = question
  end
  return questions
end

---`text` on one line: its line ends as spaces.
---@param text string
---@return string
local function one_line(text)
  return (text:gsub("%s*\n%s*", " "))
end

---The text of one answer: the labels joined with ", ", or the text typed.
---@param answer duet.ask.Answer
---@return string
function M.answer_text(answer)
  if answer.labels then
    return table.concat(answer.labels, ", ")
  end
  return one_line(answer.text or "")
end

---The tool's result: one line per question, `<question> → <answer>`; M.DISMISSED when the
---call was dismissed (`answers` nil).
---@param questions duet.ask.Question[]
---@param answers duet.ask.Answer[]|nil one per question, in order
---@return string
function M.text(questions, answers)
  if not answers then
    return M.DISMISSED
  end
  local lines = {}
  for i, question in ipairs(questions) do
    local answer = answers[i] or {}
    lines[i] = ("%s → %s"):format(one_line(question.question), M.answer_text(answer))
  end
  return table.concat(lines, "\n")
end

return M
