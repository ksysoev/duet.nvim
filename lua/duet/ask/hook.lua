---@brief The hook `ask_user`'s handler: the agent's own question tool, before it asks the user,
--- runs duet's hook (`bridge/hook.lua`, configured by an adapter with `capabilities.question_hook`;
--- Claude Code runs it as its PreToolUse hook of AskUserQuestion), and the questions open in duet's
--- question popup (duet.ask), as the MCP tool ask_user's do. The adapter knows the agent's formats:
--- `read_questions` finds the questions in the payload, `question_answer` words the answer. The
--- answers answer the tool call; Esc refuses it with "The user dismissed the question."; the
--- popup's `t` hands it back, with no decision, and so does anything that goes wrong (questions
--- off, a payload duet cannot read, a question that already waits): the agent asks in its own
--- dialog. When the hook process goes (the agent's hook timeout, `ask.timeout`), the broker cancels
--- the request and the popup closes. See |duet-tools-ask_user|.

local M = {}

-- No decision: the agent asks in its own dialog.
local NONE = { exit_code = 0 }

---The answers of `questions` for the agent: each question's text, as the adapter gave it
---(`texts`), to its answer's text.
---@param questions duet.ask.Question[]
---@param texts string[]
---@param answers duet.ask.Answer[]
---@return table<string, string>
local function answer_map(questions, texts, answers)
  local model = require("duet.ask.model")
  local map = {}
  for i, question in ipairs(questions) do
    map[texts[i] or question.question] = model.answer_text(answers[i] or {})
  end
  return map
end

---Run the hook `ask_user`: ask the payload's questions in the popup; the request is settled once
---the user answers, dismisses or hands them back. Returns no decision at once when questions are
---off (`ask.enabled`, read now: a session started before it changed still runs the hook), the
---session is unknown, the payload has no questions duet can ask, or a question already waits in
---the session. The payload and the result are in the format of the session's agent: its adapter
---reads and writes them.
---@param payload table the hook's payload (e.g. Claude Code's PreToolUse input)
---@param req duet.broker.Request
---@return duet.broker.HookResult|nil
function M.call(payload, req)
  if not require("duet.config").get().ask.enabled then
    return NONE
  end
  local log = require("duet.log")
  local _, session, session_err = require("duet.tools.common").session(req, "strict", "ask")
  if not session then
    -- No adapter to answer in the agent's format: no output, as the hook fails open.
    log.warn("%s", session_err)
    return NONE
  end
  local agents = require("duet.agents")
  local agent = session.agent
  local questions, err, texts = agents.read_questions(agent, payload)
  if not questions then
    log.warn("%s: the agent asks in its own dialog", err)
    return NONE
  end
  local ask = require("duet.ask")
  if ask.busy(session.id) then
    require("duet.util").notify(
      "ask: a question already waits for you in this session; the agent asks this one in its own dialog",
      vim.log.levels.WARN
    )
    return NONE
  end
  local handle, ask_err = ask.ask({
    session_id = session.id,
    questions = questions,
    on_answer = function(answers, open_err)
      if not req:pending() then
        return
      end
      if open_err then
        log.warn("%s: the agent asks in its own dialog", open_err)
        req:resolve(NONE)
        return
      end
      if not answers then
        req:resolve(agents.question_answer(agent, nil, require("duet.ask.model").DISMISSED, payload))
        return
      end
      req:resolve(agents.question_answer(agent, answer_map(questions, texts or {}, answers), nil, payload))
    end,
    on_hand_back = function()
      if req:pending() then
        req:resolve(NONE)
      end
    end,
  })
  if not handle then
    log.warn("%s: the agent asks in its own dialog", ask_err or "ask: cannot ask")
    return NONE
  end
  req:on_cancel(function()
    handle:cancel()
  end)
end

return M
