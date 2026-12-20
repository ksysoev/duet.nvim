---@brief A review an agent waits on: the broker request of its tool call stays pending until the
--- user is done with the review, then it is answered exactly once. `q` answers with the
--- annotations, `Q` or closing the tab with the owner's "closed" answer. One such review per agent
--- session at a time. When the agent stops waiting (it cancelled the call, or it timed out), or
--- after an `O` that handed annotations over, the review stays open and `q` sends the annotations
--- as a prompt to the agent that asked, as |:Duet-review| does; that review closes when the same
--- agent session asks for its next review.
---
--- The owner (a tool such as `request_review`, or a hook such as `plan_review`) parses its
--- arguments and resolves what to review; this module owns the state: which agent sessions wait
--- (`busy`, `hold`), the review sessions they no longer wait for, and the answers. The owner gives
--- the request, a function that opens the review session and the answers
--- (duet.review.WaitingAnswers): a tool's text, or a hook's duet.broker.HookResult.
---
--- duet.review.ui.conflict() is asked first: a review that cannot open (another view of its
--- annotation store is open) fails, telling the user, before it closes or supersedes the
--- session's earlier review or leaves Terminal mode. A superseded view stands in no one's way.

local util = require("duet.util")
local M = {}

---@alias duet.review.WaitingAnswer string|duet.broker.HookResult a tool's answer, or a hook's

---@class duet.review.WaitingAnswers what `req` is resolved with: a tool's text, or a hook's result
---@field approved duet.review.WaitingAnswer the answer of a `q` without annotations
---@field closed duet.review.WaitingAnswer the answer of `Q`, or of the view going away without `q`
---@field no_store fun(err: string): duet.review.WaitingAnswer the answer of a `q` in a review whose store failed to open
---@field annotated? fun(text: string, annotations: duet.Annotation[]): duet.review.WaitingAnswer the answer of a `q` with annotations, from their revdiff text and the annotations (default: the text)

---@class duet.review.WaitingHooks what the review session the owner opens must be given
---@field exclusive boolean
---@field guard_ms integer
---@field on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---@field agent fun(): string|nil the name of the agent that asked, for the review history
---@field side_conversation fun(): string|nil, duet.Session|nil the same, and its session: the agent `c` asks is the one that waits, in a session of its own

---@class duet.review.WaitingOpts
---@field name string the tool's name, the prefix of the errors the request is rejected with
---@field source duet.review.SourceLike what the review shows, checked for a review of the same changes already open
---@field answers duet.review.WaitingAnswers
---@field prompt? duet.review.PromptFn the prompt `q` and `O` send once the agent no longer waits (default: duet.review.deliver.review_prompt())
---@field open fun(hooks: duet.review.WaitingHooks): duet.review.ReviewSession|nil, string|nil opens the review session with `hooks` (duet.review.session.ReviewSession.new)

-- The request of each agent session whose agent waits for a review, by session id.
---@type table<string, duet.broker.Request>
local pending = {}

-- The review of each agent session that the agent no longer waits for and that is still open
-- (`q` sends a prompt), by session id: the session's next review closes it.
---@type table<string, duet.review.ReviewSession>
local prompting = {}

---The agent of `req`'s session no longer waits for its review.
---@param req duet.broker.Request
local function release(req)
  if pending[req.session_id] == req then
    pending[req.session_id] = nil
  end
end

---Whether the agent of session `session_id` waits for a review: it may not ask for another.
---A request whose bridge is gone (`req:connected()`: e.g. the agent killed a hook past its
---timeout, not yet seen by the channel watch) waits no more: it is cancelled now, its review
---sends a prompt from then on, and the session may ask again.
---@param session_id string
---@return boolean
function M.busy(session_id)
  local req = pending[session_id]
  if req and not req:connected() then
    release(req)
    return false
  end
  return req ~= nil
end

---Mark the agent of `req`'s session as waiting for a review, from now on (e.g. while the
---changes to review are read): `busy()` is true until the request is answered or the agent stops
---waiting. Call `open()` with the same request next, or `reject()`.
---@param req duet.broker.Request
function M.hold(req)
  pending[req.session_id] = req
  -- The agent may ask again once it stops waiting; cancelled before the review opens, nothing
  -- opens. Past the agent's own timeout, the broker cancels the request with the reason
  -- "timeout" (on_timeout "cancel"): the review stops waiting as after a cancel.
  req:on_cancel(function()
    release(req)
  end)
end

---Reject `req` with `err` before its review opened: the agent no longer waits.
---@param req duet.broker.Request
---@param err string
function M.reject(req, err)
  release(req)
  req:reject(err)
end

---Leave Terminal, Insert and Replace mode, so the review opens in Normal mode, also when the
---user was typing in the agent's terminal.
---@return boolean left the user was in one of them
local function stop_insert()
  local first = vim.api.nvim_get_mode().mode:sub(1, 1)
  if first == "t" or first == "i" or first == "R" then
    vim.cmd.stopinsert()
    return true
  end
  return false
end

---Open the review and settle `req` once the user is done with it.
---@param req duet.broker.Request
---@param opts duet.review.WaitingOpts
local function open(req, opts)
  local answers = opts.answers
  local done = false
  ---@param answer duet.review.WaitingAnswer
  local function finish(answer)
    if done then
      return
    end
    done = true
    release(req)
    if req:pending() then
      req:resolve(answer)
    end
  end
  ---The name of the agent of the session that asked, while it is registered.
  ---@return string|nil
  local function agent_name()
    local asked = require("duet.terminal").get(req.session_id)
    return asked and asked.agent.name or nil
  end
  -- Taken now, for the review history: the session may be released before the review ends.
  local asked_name = agent_name()
  local session
  -- Stop the "discarded" and "closed" listeners: once the agent no longer waits, nothing
  -- answers a discarded or closed view.
  local off_discarded, off_closed
  -- The agent of the session that asked: annotations sent as a prompt go there, never to
  -- the agent of another project.
  local send_prompt = require("duet.review.deliver").send_review_to(function()
    local agent = require("duet.terminal").get(req.session_id)
    if not agent then
      return nil, "review: the agent that asked for this review is gone"
    end
    if not agent:is_running() then
      local err = ("review: %s, which asked for this review, has exited"):format(agent:label())
      -- :Duet open never shows a side session.
      return nil, agent.side and err or (err .. ": :Duet open shows its output")
    end
    return agent
  end, opts.prompt)
  ---The agent no longer waits: `q` and `O` send the annotations as a prompt from now on.
  local function send_as_prompt()
    ---@cast session -? -- the review is open once the agent stops waiting
    -- Other reviews of the same changes may open from now on.
    session:set_exclusive(false)
    session:set_on_submit(send_prompt)
    if off_closed then
      off_discarded()
      off_closed()
    end
    if session.closed then
      -- `q` came before the cancel's on_cancel: the review is gone, nothing to close later.
      return
    end
    prompting[req.session_id] = session
    session:on("ended", function()
      if prompting[req.session_id] == session then
        prompting[req.session_id] = nil
      end
    end)
  end
  -- The session's earlier review, which the agent no longer waits for, goes: its `q` would
  -- prompt an agent waiting for this one. Its annotations stay in the store (a review of the
  -- same changes shows them). One that cannot close sends nothing any more.
  local earlier = prompting[req.session_id] ---@type duet.review.ReviewSession|nil
  if earlier and earlier.closed then
    earlier = nil
  end
  -- Refused (another review of the same changes is open): fail before the earlier review goes
  -- and the mode changes, so the user keeps both. The user learns why the agent's review did
  -- not open; the agent, what to do.
  local conflict, in_way = require("duet.review.ui").conflict(opts.source, true, earlier and { earlier.view } or nil)
  if conflict then
    -- Free the session before the message: a vim.notify that runs code may ask again.
    release(req)
    util.notify("review: the agent's review could not open: " .. conflict:gsub("^review: ", ""), vim.log.levels.WARN)
    if in_way and in_way.exclusive then
      M.reject(
        req,
        opts.name
          .. ": the user is reviewing the same changes or document for another agent; ask them to finish that review, then call again"
      )
    else
      M.reject(
        req,
        opts.name
          .. ": the user has another review of the same changes or document open; ask them to close it, then call again"
      )
    end
    return
  end
  prompting[req.session_id] = nil
  local earlier_note = ""
  if earlier then
    if earlier.view:close() then
      earlier_note = " (the earlier one is closed)"
    else
      require("duet.log").warn("%s: cannot close the earlier review of session %s", opts.name, req.session_id)
      earlier:set_on_submit(function()
        return nil, "review: superseded by a newer review of the agent"
      end)
      -- It no longer keeps reviews of the same changes out, this one and later ones.
      earlier.view:supersede()
      earlier:end_conversation()
      earlier_note = " (the earlier one is superseded: its q sends nothing)"
    end
  end
  ---@return string|nil
  local function asked_agent()
    return asked_name or agent_name()
  end
  ---@return string|nil name
  ---@return duet.Session|nil session
  local function asked_side()
    return asked_agent(), require("duet.terminal").get(req.session_id)
  end
  -- Keys typed for the window the user was typing in must not submit the review.
  local typing = stop_insert()
  local err
  session, err = opts.open({
    exclusive = true,
    guard_ms = typing and require("duet.config").get().review.key_guard_ms or 0,
    on_submit = function(text, annotations, info)
      ---@cast session -? -- set by now: the review is open
      -- connected(): a bridge gone since the last watch of its channel (e.g. a hook the agent
      -- killed past its timeout) would get the answer nowhere; this cancels its request now.
      if not req:connected() then
        -- Cancelled, its on_cancel not run yet (it runs on the next turn): a prompt, as after it.
        done = true
        send_as_prompt()
        return send_prompt(text, annotations, info)
      end
      if not info.final and text == "" then
        -- An `O` with nothing to hand over: the agent keeps waiting.
        util.notify("review: no annotations, nothing sent")
        return true
      end
      if text == "" then
        local _, store_err = session.view:annotations()
        if store_err then
          finish(answers.no_store(store_err))
          return true
        end
        finish(answers.approved)
      else
        finish(answers.annotated and answers.annotated(text, annotations) or text)
      end
      if not info.final then
        send_as_prompt()
        util.notify("review: annotations sent to the agent; q now sends further annotations as a prompt")
      end
      return true
    end,
    agent = asked_agent,
    side_conversation = asked_side,
  })
  if not session then
    M.reject(req, opts.name .. ": " .. (err or "cannot open the review"):gsub("^review: ", ""))
    return
  end
  -- `Q`, or the view gone without `q` or `Q`: the "closed" answer.
  off_discarded = session:on("discarded", function()
    finish(answers.closed)
  end)
  off_closed = session:on("closed", function()
    finish(answers.closed)
  end)
  req:on_cancel(function(reason)
    if done then
      return
    end
    done = true
    if session.closed then
      return
    end
    require("duet.log").debug("%s: request %d: the agent stopped waiting: %s", opts.name, req.id, reason)
    send_as_prompt()
    util.notify("review: the agent stopped waiting: q sends the annotations as a prompt", vim.log.levels.WARN)
  end)
  -- One line: a longer message would wait for Enter, which blocks the editor (and the bridge's
  -- polls). The panel shows the description.
  util.notify("review: the agent asked for a review" .. earlier_note .. ": q submits, Q discards")
end

---Open the review `req` waits for (after `hold(req)`), and answer `req` once the user is done with it (see the module's description).
---Refused when another review of the same changes or document is open: `req` is rejected and nothing
---changes. An error while opening rejects `req` too. When the agent stopped waiting meanwhile
---(`req` is no longer pending), nothing opens and the session no longer waits.
---@param req duet.broker.Request
---@param opts duet.review.WaitingOpts
function M.open(req, opts)
  if not req:pending() then
    release(req)
    return
  end
  local ok, open_err = pcall(open, req, opts)
  if not ok then
    M.reject(req, util.error_line(opts.name, open_err))
  end
end

---The agent sessions with a review the agent waits for, and with one it no longer waits for that
---is still open (`q` sends a prompt), each sorted.
---@return { pending: string[], prompting: string[] }
function M.state()
  local function keys(t)
    local out = vim.tbl_keys(t)
    table.sort(out)
    return out
  end
  return { pending = keys(pending), prompting = keys(prompting) }
end

return M
