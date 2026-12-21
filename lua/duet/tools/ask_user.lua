---@brief The `ask_user` MCP tool: the agent asks the user 1 to 4 questions, each with 2 to 4
--- options, in duet's question popup (duet.ask), and the call waits until the user answers:
--- one line per question, `<question> → <answer>` (the labels picked, or the text typed), or
--- "The user dismissed the question." One question per agent session at a time. When the agent
--- stops waiting (it cancelled the call, or it timed out), the popup closes. Off with
--- `ask.enabled = false`. See |duet-tools-ask_user|.

local M = {}

---Run `ask_user`: parse the questions and ask them; the request is settled once the user
---answers or dismisses them. Returns nothing (the request settles later) or `nil, err` for bad
---arguments, questions turned off, or a question that already waits in this session.
---@param args table the tool's arguments: questions
---@param req duet.broker.Request
---@return nil
---@return string|nil err
function M.call(args, req)
  if not require("duet.config").get().ask.enabled then
    return nil, "ask_user: questions are off in this editor (ask.enabled is false); ask the user in your reply"
  end
  local _, session, session_err = require("duet.tools.common").session(req, "strict", "ask_user")
  if not session then
    return nil, session_err
  end
  local model = require("duet.ask.model")
  local questions, err = model.parse("ask_user", args)
  if not questions then
    return nil, err
  end
  local ask = require("duet.ask")
  if ask.busy(session.id) then
    return nil, "ask_user: a question already waits for the user in this session; wait for its answer"
  end
  local handle, ask_err = ask.ask({
    session_id = session.id,
    questions = questions,
    on_answer = function(answers, open_err)
      if not req:pending() then
        return
      end
      if open_err then
        req:reject("ask_user: " .. open_err:gsub("^ask: ", ""))
        return
      end
      req:resolve(model.text(questions, answers))
    end,
  })
  if not handle then
    return nil, "ask_user: " .. (ask_err or "cannot ask"):gsub("^ask: ", "")
  end
  req:on_cancel(function()
    handle:cancel()
  end)
end

return M
