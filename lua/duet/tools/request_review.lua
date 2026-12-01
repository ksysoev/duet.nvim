---@brief The `request_review` MCP tool: the agent asks the user to review its changes. A review
--- session (duet.review.session) opens in a new tab, and the call waits until the user is done:
--- `q` answers with the annotations in the revdiff format (duet.review.format), `Q` or closing
--- the tab with "closed without comments". One such review per agent session at a time. When
--- the agent stops waiting (it cancelled the call, or it timed out), the review stays open and
--- `q` sends the annotations as a prompt, as |:Duet-review| does. See |duet-tools-request_review|.

local M = {}

M.APPROVED = "No annotations. The user approved the changes."
M.CLOSED = "The user closed the review without comments."
-- The answer of a `q` in a review that cannot take annotations (its store failed to open).
M.NO_STORE = "The review could not take annotations: %s. Ask the user for their review."

-- The request of each agent session whose agent waits for a review, by session id.
---@type table<string, integer>
local pending = {}

-- The review of each agent session that the agent no longer waits for and that is still open
-- (`q` sends a prompt), by session id: the session's next review closes it.
---@type table<string, duet.review.ReviewSession>
local prompting = {}

---The agent of `req`'s session no longer waits for its review.
---@param req duet.broker.Request
local function release(req)
  if pending[req.session_id] == req.id then
    pending[req.session_id] = nil
  end
end

---@param msg string
---@param level? integer
local function notify(msg, level)
  require("duet.util").notify(msg, level)
end

---An argument as given, with JSON null as missing.
---@param value any
---@return any
local function arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

---The root of the session the call comes from, or nil and an error for a session duet does
---not know (its changes cannot be told).
---@param req duet.broker.Request
---@return string|nil root
---@return string|nil err
local function session_root(req)
  local session = req.session_id and require("duet.terminal").get(req.session_id)
  if not session then
    return nil, "request_review: the agent's session is unknown to duet"
  end
  return session.root
end

---The review spec of the arguments, from `root`.
---@param args table
---@param root string
---@return duet.review.Spec|nil spec
---@return string|nil description
---@return string|nil err
local function parse(args, root)
  local values = {}
  for _, field in ipairs({ { "base", "string" }, { "against", "string" }, { "description", "string" } }) do
    local name, kind = field[1], field[2]
    local value = arg(args[name])
    if value ~= nil and type(value) ~= kind then
      return nil, nil, ("request_review: %s must be a %s"):format(name, kind)
    end
    values[name] = value ~= "" and value or nil
  end
  if values.description then
    values.description = values.description:gsub("\r\n?", "\n")
  end
  for _, name in ipairs({ "staged", "untracked" }) do
    local value = arg(args[name])
    if value ~= nil and type(value) ~= "boolean" then
      return nil, nil, ("request_review: %s must be a boolean"):format(name)
    end
    values[name] = value
  end
  if values.against and not values.base then
    return nil, nil, "request_review: against needs base"
  end
  local files = arg(args.files)
  if files ~= nil then
    if type(files) ~= "table" or (next(files) ~= nil and not vim.islist(files)) then
      return nil, nil, "request_review: files must be an array of paths"
    end
    for _, path in ipairs(files) do
      if type(path) ~= "string" or path == "" then
        return nil, nil, "request_review: files must be an array of paths"
      end
    end
    files = #files > 0 and files or nil
  end
  return {
    cwd = root,
    base = values.base,
    against = values.against,
    staged = values.staged or nil,
    files = files,
    -- An agent creates files: they are in its review unless it says otherwise.
    untracked = values.untracked ~= false,
  },
    values.description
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
---@param source duet.review.Source
---@param spec duet.review.Spec
---@param description? string
local function open(req, source, spec, description)
  local session_mod = require("duet.review.session")
  local done = false
  local function finish(text)
    if done then
      return
    end
    done = true
    release(req)
    if req:pending() then
      req:resolve(text)
    end
  end
  local session
  -- The agent of the session that asked: annotations sent as a prompt go there, never to
  -- the agent of another project.
  local send_prompt = session_mod.send_review_to(function()
    local agent = require("duet.terminal").get(req.session_id)
    if not agent then
      return nil, "review: the agent that asked for this review is gone"
    end
    if not agent:is_running() then
      return nil,
        ("review: %s, which asked for this review, has exited: :Duet open shows its output"):format(agent.agent.name)
    end
    return agent
  end)
  ---The agent no longer waits: `q` and `O` send the annotations as a prompt from now on.
  local function send_as_prompt()
    ---@cast session -? -- the review is open once the agent stops waiting
    -- Other reviews of the same changes may open from now on.
    session:set_exclusive(false)
    session:set_on_submit(send_prompt)
    session:clear_on_close()
    prompting[req.session_id] = session
    session:on_end(function()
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
  local conflict, in_way = require("duet.review.ui").conflict(source, true, earlier and { earlier.view } or nil)
  if conflict then
    release(req)
    notify("review: the agent's review could not open: " .. conflict:gsub("^review: ", ""), vim.log.levels.WARN)
    if in_way and in_way.exclusive then
      req:reject(
        "request_review: the user is reviewing the same changes for another agent; ask them to finish that review, then call again"
      )
    else
      req:reject(
        "request_review: the user has another review of the same changes open; ask them to close it, then call again"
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
      require("duet.log").warn("request_review: cannot close the earlier review of session %s", req.session_id)
      earlier:set_on_submit(function()
        return nil, "review: superseded by a newer review of the agent"
      end)
      -- It no longer keeps reviews of the same changes out, this one and later ones.
      earlier.view:supersede()
      earlier_note = " (the earlier one is superseded: its q sends nothing)"
    end
  end
  -- Keys typed for the window the user was typing in must not submit the review.
  local typing = stop_insert()
  local err
  session, err = session_mod.ReviewSession.new({
    source = source,
    spec = spec,
    description = description,
    exclusive = true,
    guard_ms = typing and require("duet.config").get().review.key_guard_ms or 0,
    on_submit = function(text, annotations, info)
      ---@cast session -? -- set by now: the review is open
      if not req:pending() then
        -- Cancelled, its on_cancel not run yet (it runs on the next turn): a prompt, as after it.
        done = true
        send_as_prompt()
        return send_prompt(text, annotations, info)
      end
      if not info.final and text == "" then
        -- An `O` with nothing to hand over: the agent keeps waiting.
        notify("review: no annotations, nothing sent")
        return true
      end
      if text == "" and not session.view.store then
        finish(M.NO_STORE:format(session.view.store_error or "no store"))
        return true
      end
      finish(text ~= "" and text or M.APPROVED)
      if not info.final then
        send_as_prompt()
        notify("review: annotations sent to the agent; q now sends further annotations as a prompt")
      end
      return true
    end,
    on_discard = function()
      finish(M.CLOSED)
    end,
    on_close = function()
      finish(M.CLOSED)
    end,
    reopen = ("open it again with :%s"):format(require("duet.review.args").command("Duet review", spec)),
  })
  if not session then
    release(req)
    req:reject("request_review: " .. (err or "cannot open the review"):gsub("^review: ", ""))
    return
  end
  req:on_cancel(function(reason)
    if done then
      return
    end
    done = true
    if session.closed then
      return
    end
    require("duet.log").debug("request_review: request %d: the agent stopped waiting: %s", req.id, reason)
    send_as_prompt()
    notify("review: the agent stopped waiting: q sends the annotations as a prompt", vim.log.levels.WARN)
  end)
  -- One line: a longer message would wait for Enter, which blocks the editor (and the bridge's
  -- polls). The panel shows the description.
  notify("review: the agent asked for a review" .. earlier_note .. ": q submits, Q discards")
end

---For tests: the sessions with a review the agent waits for, and with one it no longer waits
---for that is still open.
---@return { pending: string[], prompting: string[] }
function M._state()
  local function keys(t)
    local out = vim.tbl_keys(t)
    table.sort(out)
    return out
  end
  return { pending = keys(pending), prompting = keys(prompting) }
end

---Run `request_review`: resolve the changes to review and open them; the request is settled
---once the user submits or discards the review. Returns nothing (the request settles later)
---or `nil, err` for bad arguments or a review already open for this session.
---@param args table the tool's arguments: base, against, staged, untracked, files, description
---@param req duet.broker.Request
---@return nil
---@return string|nil err
function M.call(args, req)
  args = arg(args) or {}
  local sid = req.session_id
  if pending[sid] then
    return nil, "request_review: a review is already open for this session; wait for the user to finish it"
  end
  local root, root_err = session_root(req)
  if not root then
    return nil, root_err
  end
  local spec, description, err = parse(args, root)
  if not spec then
    return nil, err
  end
  pending[sid] = req.id
  -- The agent may ask again once it stops waiting; cancelled while the changes are read,
  -- nothing opens.
  req:on_cancel(function()
    release(req)
  end)
  -- An agent that gives up on the call without cancelling it would block its later calls:
  -- past the agent's own timeout, the review stops waiting as after a cancel.
  local timeout_ms = require("duet.config").get().tool_timeout_ms
  require("duet.util").poll(timeout_ms, function()
    return not req:pending()
  end, function(poll_err, timed_out)
    if poll_err then
      require("duet.log").error("request_review: request %d: its timeout failed: %s", req.id, poll_err)
    elseif timed_out and req:pending() then
      req:cancel("timeout")
    end
  end, { later = true, interval_ms = math.min(timeout_ms, 1000), name = "request_review timeout" })
  require("duet.review.source").resolve(spec, function(source, resolve_err)
    if not req:pending() then
      return
    end
    if not source then
      release(req)
      req:reject(("request_review: %s"):format(resolve_err or "cannot resolve the review"))
      return
    end
    local ok, open_err = pcall(open, req, source, spec, description)
    if not ok then
      release(req)
      req:reject(require("duet.util").error_line("request_review", open_err))
    end
  end)
end

return M
