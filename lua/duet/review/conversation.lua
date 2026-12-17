---@brief The side conversation of a review (|duet-review-ask|): the user asks about a place of the
--- review, and a second session of the agent (a side session, duet.terminal.start_side()) answers in
--- its own terminal, in a float over the review. One per review: the first question starts it, the
--- later ones go to the same session. The agent that asked for the review, and its annotations, are
--- not touched. The review session (duet.review.session) owns it and ends it with the review.
---
--- The session starts without the main agent's conversation, so its first prompt says what this is
--- and what is reviewed (first_prompt()); a later one has only the question (question_text()).

local util = require("duet.util")
local M = {}

-- What the side session belongs to, as the user and the agent read it.
local OWNER = "a review"
-- A second review would take the place of the one the user asks from, so the agent may not open one.
local TOOLS_OFF = { "request_review", "review_document", "explain" }
local HOOKS_OFF = { "plan_review" }

M.INTRO = "This is a side conversation: the user has a code review open in their editor and asks you about it "
  .. "here. Only read and explain: never change, create or delete a file, and run no command that does. "
  .. "What should change, the user writes down as annotations in the review."

---The prompt of a question: its place, the lines quoted, and the text. It starts with a word, as
---an agent may take a path's first character (`/`, `!`, `@`) as a command. Pure.
---@param question duet.review.Question
---@return string
function M.question_text(question)
  local parts = { ("About %s:"):format(question.place) }
  for _, line in ipairs(question.lines) do
    parts[#parts + 1] = line == "" and ">" or ("> " .. line)
  end
  parts[#parts + 1] = ""
  parts[#parts + 1] = question.text
  return table.concat(parts, "\n")
end

---The first prompt of a conversation: what it is for, what is reviewed, the review's description
---(none: left out), then the question. Pure.
---@param question duet.review.Question
---@param title string what is reviewed, e.g. "main...HEAD (2 commits)"
---@param description? string
---@return string
function M.first_prompt(question, title, description)
  local parts = { M.INTRO, "Under review: " .. title }
  description = vim.trim(description or "")
  if description ~= "" then
    parts[#parts + 1] = "The description of the review:\n" .. description
  end
  parts[#parts + 1] = M.question_text(question)
  return table.concat(parts, "\n\n")
end

---@class duet.review.ConversationOpts
---@field agent? fun(): string|nil the name of the agent to talk to, asked when the session starts (nil: the default)
---@field root string the project's root, where the agent runs: the places are relative to it
---@field title fun(): string what is reviewed, in words
---@field description? string the review's description

---@class duet.review.Conversation
---@field private opts duet.review.ConversationOpts
---@field private session? duet.Session
---@field private introduced boolean the session got, or is about to get, its first prompt
local Conversation = {}
Conversation.__index = Conversation
M.Conversation = Conversation

---A conversation that has not started: its first question starts the agent.
---@param opts duet.review.ConversationOpts
---@return duet.review.Conversation
function Conversation.new(opts)
  return setmetatable({ opts = opts, introduced = false }, Conversation)
end

---@param err string|nil
local function report(err)
  util.notify(("review: the side conversation failed: %s"):format(err or "unknown error"), vim.log.levels.ERROR)
end

---Ask `question`: start the agent when it does not run (never started, or exited), send it the
---question, and move the cursor to its float. An empty question only shows the conversation again,
---if there is one. Errors are shown.
---@param question duet.review.Question
function Conversation:ask(question)
  if question.text == "" then
    self:show()
    return
  end
  if not (self.session and self.session:is_running()) and not self:start() then
    return
  end
  local session = self.session --[[@as duet.Session]]
  local first = not self.introduced
  local text = first and M.first_prompt(question, self.opts.title(), self.opts.description) or M.question_text(question)
  self.introduced = true
  ---@param err? string
  ---@param info? duet.SendInfo
  local function done(err, info)
    -- Not this conversation's session any more: ended with its review, or replaced.
    if not err or self.session ~= session then
      return
    end
    -- Not sent, and not left in the agent's input box either: the next question says it all again.
    if first and not (info and info.pasted) then
      self.introduced = false
    end
    report(err)
  end
  local ok, err = require("duet.send").send(text, { session = session, focus = true, on_done = done })
  if not ok then
    done(err or "cannot send the question")
  end
end

---Show the conversation and move the cursor to it, also once its agent has exited (its last
---output); nothing without one.
---@private
function Conversation:show()
  if not self.session or self.session:state() == "released" then
    return
  end
  local win, err = self.session:focus()
  if not win then
    report(err)
  end
end

---Start the agent, in place of one that has exited.
---@private
---@return boolean ok false: why is shown
function Conversation:start()
  local session, err = require("duet.terminal").start_side({
    owner = OWNER,
    agent = self.opts.agent and self.opts.agent() or nil,
    root = self.opts.root,
    tools_off = TOOLS_OFF,
    hooks_off = HOOKS_OFF,
  })
  if not session then
    report(err)
    return false
  end
  self:stop()
  self.session = session
  return true
end

---End the conversation: its agent is stopped and its terminal goes. A later question starts a new
---one.
function Conversation:stop()
  local session = self.session
  self.session, self.introduced = nil, false
  if session and session:state() ~= "released" then
    local ok, err = session:stop()
    if not ok then
      require("duet.log").warn("review: the side conversation: %s", err)
    end
  end
end

return M
