---@brief Plan review: the agent's plan, before it leaves plan mode, opens as a document review
--- (|duet-review-document|) that the agent waits on. The agent runs duet's hook `plan_review`
--- (`bridge/hook.lua`, configured by an adapter with `capabilities.plan_hook`; Claude Code runs it
--- as its PreToolUse hook of ExitPlanMode) with a payload that carries the plan. `q` with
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
-- The reason of an allow (plan.approve = "allow").
M.APPROVED = "The user approved the plan in duet."

---The hook's result for the agent: no decision for nil, else the PreToolUse decision `decision`
---with `reason`, as one line of JSON on stdout. Pure.
---@param decision? "allow"|"deny"
---@param reason? string
---@return duet.broker.HookResult
function M.result(decision, reason)
  if not decision then
    return { exit_code = 0 }
  end
  local output = {
    hookSpecificOutput = {
      hookEventName = "PreToolUse",
      permissionDecision = decision,
      permissionDecisionReason = reason,
    },
  }
  return { exit_code = 0, stdout = require("duet.utf8").encode(output) }
end

---The answer of a `q` with annotations: deny, with the `review.header` option, a blank line and the
---annotations' revdiff text as the reason (the prompt a review sends to the agent).
---@param text string the annotations in the revdiff format
---@return duet.broker.HookResult
function M.deny(text)
  local header = require("duet.config").get().review.header
  local reason = (header and header ~= "") and (header .. "\n\n" .. text) or text
  return M.result("deny", reason)
end

---The answer of a `q` without annotations, from the `plan.approve` option read now: an allow
---for "allow", else no decision.
---@return duet.broker.HookResult
function M.approved()
  if require("duet.config").get().plan.approve == "allow" then
    return M.result("allow", M.APPROVED)
  end
  return M.result(nil)
end

---The plan of a hook payload: `tool_input.plan`, else the file at `tool_input.planFilePath`
---(relative to `root`, or absolute).
---@param payload any the hook's JSON payload
---@param root string
---@return string[]|nil lines
---@return string|nil err "plan: …"
function M.plan_text(payload, root)
  local arg = require("duet.tools.common").arg
  payload = arg(payload)
  local input = type(payload) == "table" and arg(payload.tool_input) or nil
  if type(input) ~= "table" then
    return nil, "plan: no tool_input in the payload"
  end
  local document = require("duet.review.document")
  local plan, path = arg(input.plan), arg(input.planFilePath)
  if type(plan) == "string" and vim.trim(plan) ~= "" then
    return document.text_lines(plan)
  end
  if type(path) == "string" and path ~= "" then
    local lines, err = document.read(path, root, "plan")
    if not lines then
      return nil, err
    end
    return lines
  end
  return nil, "plan: no plan in the payload"
end

---Run the hook `plan_review`: open the plan's review; the request is settled once the user
---submits or discards it. Returns no decision at once when the payload has no plan, the session
---is unknown, or the session already waits for a review.
---@param payload table the hook's payload (Claude Code's PreToolUse input)
---@param req duet.broker.Request
---@return duet.broker.HookResult|nil
function M.call(payload, req)
  local log = require("duet.log")
  local waiting = require("duet.review.waiting")
  if waiting.busy(req.session_id) then
    require("duet.util").notify(
      "plan: a review is already open for this session; the agent asks for the plan's approval itself",
      vim.log.levels.WARN
    )
    return M.result(nil)
  end
  local root, _, root_err = require("duet.tools.common").session(req, "strict", "plan")
  if not root then
    log.warn("%s", root_err)
    return M.result(nil)
  end
  local lines, err = M.plan_text(payload, root)
  if not lines then
    log.warn("%s: no review", err)
    return M.result(nil)
  end
  ---@type duet.review.Document
  local doc = { title = M.TITLE, lines = lines, filetype = "markdown", root = root }
  -- Read now: the review's `q` answers as the option said when the plan opened.
  local approved = M.approved()
  waiting.hold(req)
  -- On a later turn, as a review of changes opens once they are read: the handler returns first.
  vim.schedule(function()
    waiting.open(req, {
      name = "plan_review",
      source = require("duet.review.document").source(doc),
      answers = {
        approved = approved,
        closed = M.result(nil),
        no_store = function(store_err)
          log.warn("plan: the review could not take annotations: %s", store_err)
          return M.result(nil)
        end,
        annotated = M.deny,
      },
      open = function(hooks)
        return require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", hooks, {
          document = doc,
          description = M.HEADER,
          reopen = "ask the agent to present its plan again",
        }))
      end,
    })
  end)
end

return M
