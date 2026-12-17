---@brief Plan review: the agent's plan, before it leaves plan mode, opens as a document review
--- (|duet-review-document|) that the agent waits on. The agent runs duet's hook `plan_review`
--- (`bridge/hook.lua`, configured by an adapter with `capabilities.plan_hook`; Claude Code runs it
--- as its PreToolUse hook of ExitPlanMode) with a payload that carries the plan. The adapter knows
--- the agent's formats: `read_plan` finds the plan in the payload, `plan_decision` words the answer. `q` with
--- annotations denies the tool call with them as the reason, so the agent stays in plan mode and
--- revises the plan; `q` without annotations gives no decision (the agent asks the user itself),
--- or an allow with `plan.approve = "allow"`; `Q` or closing the tab gives no decision. Anything
--- that goes wrong gives no decision too: the agent goes on as without duet. See |duet-plan|.
--- duet.review.waiting owns the waiting.

local M = {}

-- The document's title: the file name of the annotations, `## plan.md:3 ( )`.
M.TITLE = "plan.md"
-- The review's description, in its header.
M.HEADER = "Plan review: annotate, q to send feedback / approve"
-- What the plan is, for the agent of the review's side conversation.
M.SIDE_DESCRIPTION = "The plan another session of the agent wrote in plan mode and now waits with, until the user "
  .. "has reviewed it. Do not carry it out."
-- The reason of an allow (plan.approve = "allow").
M.APPROVED = "The user approved the plan in duet."

---The hook's result for the agent: no decision for nil, else `decision` with `reason`, in the
---agent's format (its adapter's `plan_decision`, which may echo the hook's `payload`).
---@param agent duet.Agent
---@param decision? "allow"|"deny"
---@param reason? string
---@param payload? any the hook's input
---@return duet.broker.HookResult
function M.result(agent, decision, reason, payload)
  return require("duet.agents").plan_decision(agent, decision, reason, payload)
end

---The answer of a `q` with annotations: deny, with the `review.header` option, a blank line and the
---annotations' revdiff text as the reason (the prompt a review sends to the agent).
---@param agent duet.Agent
---@param text string the annotations in the revdiff format
---@return duet.broker.HookResult
function M.deny(agent, text)
  local header = require("duet.config").get().review.header
  local reason = (header and header ~= "") and (header .. "\n\n" .. text) or text
  return M.result(agent, "deny", reason)
end

---The answer of a `q` without annotations, from the `plan.approve` option read now: an allow
---for "allow" (the adapter gets the hook's payload: an agent may take an allow only with its
---input echoed), else no decision.
---@param agent duet.Agent
---@param payload? any the hook's input
---@return duet.broker.HookResult
function M.approved(agent, payload)
  if require("duet.config").get().plan.approve == "allow" then
    return M.result(agent, "allow", M.APPROVED, payload)
  end
  return M.result(agent, nil)
end

---The plan of a hook payload, as the agent's adapter finds it (`read_plan`): its text, or the
---file it names (relative to `root`, or absolute), read now.
---@param agent duet.Agent
---@param payload any the hook's JSON payload
---@param root string
---@return string[]|nil lines
---@return string|nil err "plan: …"
---@return string|nil path the absolute path of the file it was read from
function M.plan_text(agent, payload, root)
  local plan, err = require("duet.agents").read_plan(agent, payload)
  if not plan then
    return nil, err
  end
  if plan.text then
    return require("duet.fsread").text_lines(plan.text)
  end
  local lines, found = require("duet.review.document").read(plan.path --[[@as string]], root, "plan")
  if not lines then
    return nil, found
  end
  return lines, nil, found
end

---Run the hook `plan_review`: open the plan's review; the request is settled once the user
---submits or discards it. Returns no decision at once when the payload has no plan, the session
---is unknown, or the session already waits for a review. The payload and the result are in the
---format of the session's agent: its adapter reads and writes them.
---@param payload table the hook's payload (e.g. Claude Code's PreToolUse input)
---@param req duet.broker.Request
---@return duet.broker.HookResult|nil
function M.call(payload, req)
  local log = require("duet.log")
  local waiting = require("duet.review.waiting")
  local root, session, root_err = require("duet.tools.common").session(req, "strict", "plan")
  if not root or not session then
    -- No adapter to answer in the agent's format: no output, as the hook fails open.
    log.warn("%s", root_err)
    return { exit_code = 0 }
  end
  local agent = session.agent
  if waiting.busy(req.session_id) then
    require("duet.util").notify(
      "plan: a review is already open for this session; the agent asks for the plan's approval itself",
      vim.log.levels.WARN
    )
    return M.result(agent, nil)
  end
  local lines, err, path = M.plan_text(agent, payload, root)
  if not lines then
    log.warn("%s: no review", err)
    return M.result(agent, nil)
  end
  ---@type duet.review.Document
  local doc = { title = M.TITLE, lines = lines, filetype = "markdown", root = root, path = path }
  -- Read now: the review's `q` answers as the option said when the plan opened.
  local approved = M.approved(agent, payload)
  waiting.hold(req)
  -- On a later turn, as a review of changes opens once they are read: the handler returns first.
  vim.schedule(function()
    waiting.open(req, {
      name = "plan_review",
      source = require("duet.review.document").source(doc),
      answers = {
        approved = approved,
        closed = M.result(agent, nil),
        no_store = function(store_err)
          log.warn("plan: the review could not take annotations: %s", store_err)
          return M.result(agent, nil)
        end,
        annotated = function(text)
          return M.deny(agent, text)
        end,
      },
      open = function(hooks)
        return require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", hooks, {
          document = doc,
          description = M.HEADER,
          side_description = M.SIDE_DESCRIPTION,
          kind = "plan",
          reopen = "ask the agent to present its plan again",
        }))
      end,
    })
  end)
end

return M
