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
local function stop_insert()
  local first = vim.api.nvim_get_mode().mode:sub(1, 1)
  if first == "t" or first == "i" or first == "R" then
    vim.cmd.stopinsert()
  end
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
    session:set_on_submit(send_prompt)
    session:clear_on_close()
    prompting[req.session_id] = session
  end
  -- The session's earlier review, which the agent no longer waits for, goes: its `q` would
  -- prompt an agent waiting for this one. Its annotations stay in the store (a review of the
  -- same changes shows them).
  local earlier = prompting[req.session_id]
  prompting[req.session_id] = nil
  if earlier and not earlier.closed and not earlier.view:close() then
    require("duet.log").warn("request_review: cannot close the earlier review of session %s", req.session_id)
  end
  stop_insert()
  local err
  session, err = session_mod.ReviewSession.new({
    source = source,
    spec = spec,
    description = description,
    on_submit = function(text, annotations, info)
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
    req:reject(err or "request_review: cannot open the review")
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
    send_as_prompt()
    notify(
      ("review: the agent stopped waiting (%s): q sends the annotations as a prompt"):format(reason),
      vim.log.levels.WARN
    )
  end)
  local msg = "review: the agent asked for a review: q submits, Q discards"
  if description then
    msg = msg .. "\n" .. vim.split(vim.trim(description), "\n", { plain = true })[1]
  end
  notify(msg)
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
