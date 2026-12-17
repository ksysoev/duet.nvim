---@brief The side conversation of a review (|duet-review-ask|): the user asks about a place of the
--- review (or a text of it without a place), and a second session of the agent (a side session, duet.terminal.start_side()) answers in
--- its own terminal, in a float over the review. One per review: the first question starts it, the
--- later ones go to the same session. The agent that asked for the review, and its annotations, are
--- not touched. The review session (duet.review.session) owns it and ends it with the review.
---
--- The session starts with a copy of the main agent's conversation (a fork), when the agent can and has
--- one, and cannot edit files, when the agent can be kept from it (duet.terminal.start_side()). Its first
--- prompt says what this is and what is reviewed (first_prompt()), which an agent without that
--- conversation does not know; a later one has only the question (question_text()). A
--- review of one text (a document, a plan) may have no file the agent could read: the first prompt
--- names one, the text's own or a copy in the side session's run dir, which goes with the session.
--- A later prompt names the copy once the text's own file holds another text.

local util = require("duet.util")
local M = {}

-- What the side session belongs to, as the user and the agent read it.
local OWNER = "a review"
-- A second review would take the place of the one the user asks from, so the agent may not open one.
local TOOLS_OFF = { "request_review", "review_document", "explain" }
local HOOKS_OFF = { "plan_review" }

-- The directory in the side session's run dir of the copy of the text reviewed: apart from the files
-- the agent's adapter asked for, whose names a document's title may have.
local COPY_DIR = "review"
-- The longest name of that copy, in bytes: file systems allow 255.
local COPY_NAME_MAX = 100

-- Said when the agent was told of a file that now holds another text, and no copy could be written.
local GONE = "The file named before no longer holds the text under review: go by the lines quoted."

local READ_ONLY = "Only read and explain: never change, create or delete a file, and run no command that does. "
  .. "What should change, the user writes down as annotations in the review."

-- The introduction for an agent that starts without the main conversation.
M.INTRO = "This is a side conversation: the user has a review open in their editor and asks you about it "
  .. "here. "
  .. READ_ONLY

---The introduction for an agent that starts with a copy of the main conversation. The call the main
---agent waits in is cut off in the copy, and the agent would offer to run it again. Pure.
---@param waits boolean the main agent waits for the review
---@return string
function M.fork_intro(waits)
  return "This is a side conversation, with a copy of the main one so far: the user has a review open in their "
    .. "editor and asks you about it here. The main session is still running"
    .. (waits and " and waits for the user's review" or "")
    .. "; its work is not yours to go on with. A tool call shown as interrupted belongs to it: never run it "
    .. "again. "
    .. READ_ONLY
end

---Add `lines` to `parts`, quoted.
---@param parts string[]
---@param lines string[]
local function quote(parts, lines)
  for _, line in ipairs(lines) do
    parts[#parts + 1] = line == "" and ">" or ("> " .. line)
  end
end

---The prompt of a question: its place, the lines quoted, where the review is and that text quoted
---(`context`), and the question. It starts with a word, as an agent may take a path's first
---character (`/`, `!`, `@`) as a command. Pure.
---@param question duet.review.Question
---@return string
function M.question_text(question)
  local parts = { ("About %s:"):format(question.place) }
  quote(parts, question.lines)
  parts[#parts + 1] = ""
  local context = question.context
  if context then
    parts[#parts + 1] = ("The review is at %s%s"):format(context.name, #context.lines > 0 and ":" or ".")
    quote(parts, context.lines)
    parts[#parts + 1] = ""
  end
  parts[#parts + 1] = question.text
  return table.concat(parts, "\n")
end

---The first prompt of a conversation: what it is for, what is reviewed, where its text is, the
---review's description (these two left out when there is none), then the question. Pure.
---@param question duet.review.Question
---@param title string what is reviewed, e.g. "main...HEAD (2 commits)"
---@param description? string
---@param text_at? string where the agent can read the one text reviewed, as a sentence
---@param intro string M.INTRO, or M.fork_intro()'s
---@return string
function M.first_prompt(question, title, description, text_at, intro)
  local parts = { intro, "Under review: " .. title }
  if text_at then
    parts[#parts + 1] = text_at
  end
  description = vim.trim(description or "")
  if description ~= "" then
    parts[#parts + 1] = "The description of the review:\n" .. description
  end
  parts[#parts + 1] = M.question_text(question)
  return table.concat(parts, "\n\n")
end

---A file name for a copy of a text named `name`: the last part of it as a path, only with
---characters that need no quoting anywhere, without dots in front, and cut at its start when it is
---long (the end tells the file's type). Pure.
---@param name string
---@return string
function M.copy_name(name)
  local base = name:gsub("/+$", ""):match("[^/]*$"):gsub("[^%w._-]", "_")
  base = base:sub(-COPY_NAME_MAX):gsub("^%.+", "")
  return base ~= "" and base or "document"
end

---Whether the file at `path` now holds `lines`.
---@param path string
---@param lines string[]
---@return boolean
local function holds(path, lines)
  local now = require("duet.review.document").read(path, "/")
  return now ~= nil and vim.deep_equal(now, lines)
end

---Where the agent of the session with the run dir `run_dir` can read `text` as the user sees it:
---its own file while that holds it, else a copy written into the run dir.
---@param text duet.review.WholeText
---@param run_dir string
---@return string|nil sentence
---@return string|nil err the copy could not be written
---@return boolean copied
local function locate(text, run_dir)
  if text.path and holds(text.path, text.lines) then
    return ("The whole text under review is in the file %s"):format(text.path), nil, false
  end
  local copy = vim.fs.joinpath(run_dir, COPY_DIR, M.copy_name(text.name))
  -- A line break within a line stands for a NUL, as in a buffer's lines.
  local content = table.concat(vim.tbl_map(function(line)
    return (line:gsub("\n", "\0")) .. "\n"
  end, text.lines))
  local ok, err = require("duet.launch").write(run_dir, { { path = copy, content = content } })
  if not ok then
    return nil, err, false
  end
  local sentence = ("The whole text under review, as the user sees it, is in the file %s"):format(copy)
  if text.path then
    sentence = ("%s (%s does not hold this text now)"):format(sentence, text.path)
  end
  return sentence, nil, true
end

---@class duet.review.ConversationOpts
---@field agent fun(): string|nil, duet.Session|nil the name of the agent to talk to (nil: the default) and its
---  own session, asked when the conversation starts
---@field root string the project's root, where the agent runs: the places are relative to it
---@field title fun(): string what is reviewed, in words
---@field description? string the review's description
---@field whole_text? duet.review.WholeText all that is reviewed, when it is one text

---@class duet.review.Conversation
---@field private opts duet.review.ConversationOpts
---@field private session? duet.Session
---@field private introduced boolean the session got, or is about to get, its first prompt
---@field private text_at? string where the session's agent was told to read the one text reviewed
---@field private copied boolean that is a copy, which stays as it is
---@field private main? duet.Session the session whose conversation this one has a copy of
---@field private unforkable? string the id of a conversation whose copy did not start
---@field private lost? duet.Session the copy that did not start: its questions go to the session after it
local Conversation = {}
Conversation.__index = Conversation
M.Conversation = Conversation

---A conversation that has not started: its first question starts the agent.
---@param opts duet.review.ConversationOpts
---@return duet.review.Conversation
function Conversation.new(opts)
  return setmetatable({ opts = opts, introduced = false, copied = false }, Conversation)
end

---@param err string|nil
local function report(err)
  util.notify(("review: the side conversation failed: %s"):format(err or "unknown error"), vim.log.levels.ERROR)
end

---Whether `session` is a copy of a conversation that the agent could not start with, e.g. as it does not
---save them: it failed before it was ready. A user who quits it at a dialog ends it with 0.
---@param session duet.Session|nil
---@return boolean
local function copy_failed(session)
  if not session or not session.forked_from then
    return false
  end
  local _, detail = session:state()
  return not detail.was_ready and not detail.stopped and (detail.code or 0) ~= 0
end

---Ask `question`: start the agent when it does not run (never started, or exited), send it the
---question, and move the cursor to its float. An empty question only shows the conversation again,
---if there is one. Errors are shown.
---@param question duet.review.Question
---@param stay? boolean leave the cursor where it is
function Conversation:ask(question, stay)
  if question.text == "" then
    self:show()
    return
  end
  local before = self.session
  if not (before and before:is_running()) then
    local lost = copy_failed(before) and before or nil
    if lost then
      require("duet.log").warn("review: no copy of the conversation %s", lost.forked_from)
      self.unforkable = lost.forked_from
    end
    if not self:start() then
      return
    end
    self.lost = lost
  end
  local session = self.session --[[@as duet.Session]]
  local first = not self.introduced
  local told, copied = self.text_at, self.copied
  local news = self:locate_text()
  local text
  if first then
    text = self:introduce(question)
  else
    text = (news and news .. "\n\n" or "") .. M.question_text(question)
  end
  self.introduced = true
  ---@param err? string
  ---@param info? duet.SendInfo
  local function done(err, info)
    if not err then
      return
    elseif self.lost == session then
      self:ask(question, true)
      return
    elseif self.session ~= session then
      -- Not this conversation's session any more: ended with its review, or replaced.
      return
    end
    if copy_failed(session) then
      -- Ask without it. The user may have gone on to something else meanwhile.
      self:ask(question, vim.api.nvim_get_current_buf() ~= session.buf)
      return
    end
    -- Not sent, and not left in the agent's input box either: the next question says it all again.
    if not (info and info.pasted) then
      self.introduced = not first and self.introduced
      if news then
        self.text_at, self.copied = told, copied
      end
    end
    report(err)
  end
  local ok, err = require("duet.send").send(text, { session = session, focus = not stay, on_done = done })
  if not ok then
    done(err or "cannot send the question")
  end
end

---The first prompt to the session started.
---@private
---@param question duet.review.Question
---@return string
function Conversation:introduce(question)
  local intro = self.main and M.fork_intro(require("duet.review.waiting").busy(self.main.id)) or M.INTRO
  return M.first_prompt(question, self.opts.title(), self.opts.description, self.text_at, intro)
end

---Find where the running agent can read the one text reviewed, if there is one: asked before each
---question, as the text's own file may change while the review shows it. Without a file for it (said
---to the user), the question still goes out, with the lines quoted.
---@private
---@return string|nil news where it is now, when the agent was not told so
function Conversation:locate_text()
  local whole = self.opts.whole_text
  if not whole or self.copied then
    return nil
  end
  local session = self.session --[[@as duet.Session]]
  local text_at, err, copied = locate(whole, session.run_dir)
  if not text_at then
    util.notify(
      ("review: the side conversation's agent gets no copy of the text: %s"):format(err or "unknown error"),
      vim.log.levels.WARN
    )
    text_at = self.text_at and GONE
  end
  if text_at == self.text_at then
    return nil
  end
  self.text_at, self.copied = text_at, copied
  return text_at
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
  local agent, main = self.opts.agent()
  if main and main.conversation_id == self.unforkable then
    main = nil
  end
  local session, err = require("duet.terminal").start_side({
    owner = OWNER,
    agent = agent,
    fork = main,
    read_only = true,
    root = self.opts.root,
    tools_off = TOOLS_OFF,
    hooks_off = HOOKS_OFF,
  })
  if not session then
    report(err)
    return false
  end
  self:stop()
  self.session, self.main = session, session.forked_from and main or nil
  return true
end

---End the conversation: its agent is stopped and its terminal goes. A later question starts a new
---one.
function Conversation:stop()
  local session = self.session
  self.session, self.main, self.lost = nil, nil, nil
  self.introduced, self.text_at, self.copied = false, nil, false
  if session and session:state() ~= "released" then
    local ok, err = session:stop()
    if not ok then
      require("duet.log").warn("review: the side conversation: %s", err)
    end
  end
end

return M
