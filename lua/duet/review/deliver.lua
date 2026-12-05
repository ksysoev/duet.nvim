---@brief The send path of a review's annotations: the prompt they go out as (review_prompt()),
--- the order of the sends (an `O` still waiting for its agent goes before a later `q`), and
--- putting them back into the review's store when a send fails. |:Duet-review| and
--- |:Duet-annotate| give send_review() as their review session's `on_submit` (duet.review.session);
--- the agent's review (duet.review.waiting) gives send_review_to() once the agent stops waiting.

local util = require("duet.util")
local M = {}

-- The sends of the reviews that wait their turn, in the order the keys were pressed; the
-- first one runs. Each calls `done` once its text is queued in duet.send (or failed), which
-- keeps that order from then on.
---@type fun(done: fun())[]
local outbox = {}

---Run `step` once the sends before it are queued. Its `done` runs at most once, and also when
---`step` throws, so the sends after it are never stuck.
---@param step fun(done: fun())
local function in_order(step)
  local function run(current)
    local finished = false
    local function done()
      if finished then
        return
      end
      finished = true
      table.remove(outbox, 1)
      if outbox[1] then
        run(outbox[1])
      end
    end
    local ok, err = pcall(current, done)
    if not ok then
      require("duet.log").error("review: a send failed: %s", err)
      util.notify("review: sending the annotations failed: " .. util.error_message(err), vim.log.levels.ERROR)
      done()
    end
  end
  outbox[#outbox + 1] = step
  if #outbox == 1 then
    run(step)
  end
end

---The instructions to answer the questions among `annotations` (the
---`review.questions.instructions` option), or nil when none is a question
---(duet.review.format.is_question() with the `review.questions` rules) or the option is "".
---@param annotations { text: string }[]
---@return string|nil
function M.questions_block(annotations)
  local questions = require("duet.config").get().review.questions
  local block = questions.instructions
  if block == "" or not require("duet.review.format").has_questions(annotations, questions) then
    return nil
  end
  return block
end

---`text` (the revdiff format of `annotations`) with the questions_block() of the annotations,
---and a blank line, before it when there is one.
---@param text string
---@param annotations { text: string }[]
---@return string
function M.with_questions(text, annotations)
  local block = M.questions_block(annotations)
  return block and (block .. "\n\n" .. text) or text
end

---The prompt annotations are sent as, from their revdiff text, the annotations and the agent it
---goes to (nil: unknown): review_prompt(), or another an owner gives send_review_to().
---@alias duet.review.PromptFn fun(text: string, annotations: duet.Annotation[], agent?: duet.Agent): string

---The prompt annotations are sent as: the `review.header` option and a blank line (none when
---the header is empty), the questions_block() of `annotations` and a blank line when there is
---one and `agent` has the `show` tool (capabilities.mcp), then `text` (their revdiff format).
---@param text string
---@param annotations? { text: string }[] none: no questions block
---@param agent? duet.Agent the agent the prompt goes to; none, or one without MCP: no questions block
---@return string
function M.review_prompt(text, annotations, agent)
  local body = text
  if annotations and agent and agent.capabilities and agent.capabilities.mcp then
    body = M.with_questions(text, annotations)
  end
  local header = require("duet.config").get().review.header
  return (header and header ~= "") and (header .. "\n\n" .. body) or body
end

---The agent a prompt sent without a session goes to (duet.send() then ensures one): the
---target session's, else the one the `agent` option names. Nil when that one is unknown.
---@return duet.Agent|nil
function M.target_agent()
  local session = require("duet.terminal").target()
  if session then
    return session.agent
  end
  return (require("duet.agents").get(require("duet.config").get().agent))
end

---Send the annotations to the agent as a prompt: review_prompt() for the session it goes to
---(the `review.header` option, a blank line, the questions_block() and a blank line when the
---agent has MCP and one is a question, then their revdiff format), built when that session is
---known. Without annotations nothing is sent. For `O` (not final), the
---agent starts hidden when it does not run, so the review's tab is not split. When the send
---fails later, the annotations are put back into the review's store, unless the text was pasted
---into the agent's input box but not submitted (it is asking something): then they are there,
---and the message says Enter there sends them. With `agent_of`, they
---go to the session it gives (nil and an error: the send fails), which must be running. With
---`prompt`, the prompt is what it gives instead of review_prompt().
---@param text string
---@param annotations duet.Annotation[]
---@param info duet.review.SubmitInfo
---@param agent_of? fun(): duet.Session|nil, string|nil
---@param prompt? duet.review.PromptFn
---@return boolean|nil ok
---@return string|nil err
local function send_annotations(text, annotations, info, agent_of, prompt)
  if #annotations == 0 then
    util.notify("review: no annotations, nothing sent")
    return true
  end
  local bound
  if agent_of then
    local agent_err
    bound, agent_err = agent_of()
    if not bound then
      return nil, agent_err or "review: no agent to send the annotations to"
    end
  end
  ---The prompt for the session it goes to (opts.session; none: the one duet.send() picks).
  ---@param to? duet.Session
  ---@return string
  local function prompt_to(to)
    return (prompt or M.review_prompt)(text, annotations, to and to.agent or M.target_agent())
  end
  local session = info.session
  local view = session.view
  local n = #annotations
  ---@param err? string
  ---@param send_info? duet.SendInfo
  local function report(err, send_info)
    if not err then
      if not info.final then
        util.notify(("review: sent %d annotation%s to the agent"):format(n, n == 1 and "" or "s"))
      end
      return
    end
    if send_info and send_info.pasted then
      -- Put back, they would show again in the next review while the agent gets them too.
      util.notify(
        ("review: %s; the annotations are in its input box: press Enter there to send them"):format(err),
        vim.log.levels.WARN
      )
      return
    end
    local skipped = view:restore_annotations(annotations)
    local where = session.closed and (session:reopen_hint() .. " to see them") or "they are back in the review"
    if not skipped then
      where = "they are lost"
    elseif skipped > 0 then
      where = ("%s (%d not put back: their places have newer annotations)"):format(where, skipped)
    end
    util.notify(("review: sending the annotations failed: %s; %s"):format(err, where), vim.log.levels.ERROR)
  end
  local opts = {
    session = bound,
    -- Never throws: a send waiting in in_order() runs it.
    on_done = function(err, send_info)
      local ok, report_err = pcall(report, err, send_info)
      if not ok then
        require("duet.log").error("review: reporting the send failed: %s", report_err)
        util.notify("review: sending the annotations: " .. util.error_message(report_err), vim.log.levels.ERROR)
      end
    end,
  }
  local function send(done)
    local called, ok, send_err = pcall(function()
      return require("duet").send(prompt_to(opts.session), opts)
    end)
    if not called then
      ok, send_err = nil, util.error_line("review", ok)
    end
    -- The next send may go as soon as this one is queued (or failed).
    done()
    if not ok then
      opts.on_done(send_err)
    end
  end
  if info.final then
    if not outbox[1] then
      return require("duet").send(prompt_to(opts.session), opts)
    end
    -- After the sends of `O` still waiting: errors from now on go to on_done.
    in_order(send)
    return true
  end
  local agent = bound
  if not agent then
    local terminal = require("duet.terminal")
    local found = terminal.target()
    if found and found:state() == "exited" then
      -- ensure() would show its terminal, in the review's tab, with the agent's last output.
      return nil, ("review: %s has exited: :Duet open shows its output"):format(found.agent.name)
    end
    local err
    agent, err = terminal.ensure(nil, { show = false })
    if not agent then
      return nil, err
    end
  end
  opts.session = agent
  -- A send to an agent that is not ready yet shows it (it may be asking something): one
  -- just started hidden is waited for first. Errors from now on go to on_done.
  in_order(function(done)
    agent:when_ready(require("duet.config").get().send.ready_timeout_ms, function(ready_err)
      if ready_err then
        done()
        return opts.on_done(ready_err)
      end
      send(done)
    end)
  end)
  return true
end

---Send the annotations to the agent as a prompt (`q` and `O` of |:Duet-review|): the
---`review.header` option, a blank line, the instructions to answer their questions (when one is
---a question and the agent has MCP) and a blank line, then their revdiff format, to the agent of
---the current tab's project, started when it does not run. Without annotations nothing is sent. For `O`
---(not final), the agent starts hidden, so the review's tab is not split. When the send fails
---later, the annotations are put back into the review's store, unless the text was left pasted
---in the agent's input box (it is asking something): Enter there sends them.
---@param text string
---@param annotations duet.Annotation[]
---@param info duet.review.SubmitInfo
---@return boolean|nil ok
---@return string|nil err
function M.send_review(text, annotations, info)
  return send_annotations(text, annotations, info)
end

---An `on_submit` that sends the annotations as send_review() does, but to the session
---`agent_of` gives, never another one: when it gives nil and an error (e.g. the agent is gone
---or exited), the send fails and the annotations are kept. With `prompt`, the prompt is what
---it gives (e.g. a walkthrough of changes under review: duet.tools.walkthrough) instead of
---review_prompt().
---@param agent_of fun(): duet.Session|nil, string|nil
---@param prompt? duet.review.PromptFn
---@return fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
function M.send_review_to(agent_of, prompt)
  vim.validate("agent_of", agent_of, "function")
  vim.validate("prompt", prompt, "function", true)
  return function(text, annotations, info)
    return send_annotations(text, annotations, info, agent_of, prompt)
  end
end

return M
