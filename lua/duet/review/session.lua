---@brief A review session: a review view (duet.review.ui) and what becomes of its annotations.
--- The session maps `q` (submit: hand the annotations to `on_submit` and close), `Q` (discard
--- them and close, after asking when there are some) and `O` (hand them over now and keep
--- reviewing) on the view's panel and diff buffers. What submitting does is the owner's:
--- |:Duet-review| sends them to the agent as a prompt (send_review()); the agent's review
--- (duet.tools.request_review) answers its tool call. The annotations go out in the revdiff
--- format (duet.review.format).

local M = {}

---@class duet.review.SubmitInfo
---@field final boolean true for `q` (the view closes), false for `O` (it stays open)
---@field session duet.review.ReviewSession

---@class duet.review.SessionOpts
---@field source? duet.review.Source what to review
---@field document? table a document to review: not supported yet (#22)
---@field spec? duet.review.Spec what `source` was resolved from: `R` resolves it again
---@field renderer? duet.RendererFactory default: the native renderer
---@field on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---takes the annotations (`text` is their revdiff format, "" for none); returns true, or nil and
---an error: then the view and the annotations are kept
---@field on_discard? fun() called once the annotations are discarded and the view is closed
---@field on_close? fun() called once when the view goes away without `q` or `Q`, e.g. its tab
---closed with `:tabclose` (not after a `q` whose `on_submit` failed, nor when new() fails)
---@field description? string shown in the view's panel, under the label (see duet.review.ViewOpts)
---@field panel? boolean false: the view has no file panel (see duet.review.ViewOpts.panel)
---@field reopen? string how to open the review again, for messages (default "open the review again")
---@field exclusive? boolean no other review of the same annotation store opens with this one
---(see duet.review.ViewOpts.exclusive; set_exclusive() changes it)
---@field guard_ms? integer for this long after opening, every key typed in the review's tab
---(`q`, `Q`, `O`, the view's own and any other) is ignored, with one notice, e.g. keys typed for
---the window the review took the focus from (0 or nil: none; duet.review.ViewOpts.guard_ms)

---@class duet.review.ReviewSession
---@field view duet.review.View
---@field closed boolean the view is closed: the session ignores further calls
---@field private on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---@field private on_discard? fun()
---@field private on_close? fun()
---@field private end_fns fun()[]
---@field private ended? boolean `q` or `Q` closes the view: on_close is not called
---@field reopen string how to open the review again, for messages
local ReviewSession = {}
ReviewSession.__index = ReviewSession
M.ReviewSession = ReviewSession

-- The open sessions, by their view.
---@type table<duet.review.View, duet.review.ReviewSession>
local by_view = {}

---@param msg string
---@param level? integer
local function notify(msg, level)
  require("duet.util").notify(msg, level)
end

---Open a review of `opts.source` in a new tab, with the session's keys.
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil
---@return string|nil err
function ReviewSession.new(opts)
  if opts.document then
    return nil, "review: document review is not supported yet"
  end
  if not opts.source then
    return nil, "review: nothing to review"
  end
  local self = setmetatable({
    closed = false,
    on_submit = opts.on_submit,
    on_discard = opts.on_discard,
    on_close = opts.on_close,
    end_fns = {},
    reopen = opts.reopen or "open the review again",
  }, ReviewSession)
  local view, err = require("duet.review.ui").open(opts.source, {
    spec = opts.spec,
    renderer = opts.renderer,
    description = opts.description,
    panel = opts.panel,
    exclusive = opts.exclusive,
    guard_ms = opts.guard_ms,
    keys = {
      {
        lhs = "q",
        desc = "submit the annotations and close the review",
        run = function()
          self:submit()
        end,
      },
      {
        lhs = "Q",
        desc = "discard the annotations and close the review",
        run = function()
          self:discard()
        end,
      },
      {
        lhs = "O",
        desc = "submit the annotations now and keep reviewing",
        run = function()
          self:flush()
        end,
      },
    },
    on_teardown = function(v)
      self.closed = true
      by_view[v] = nil
      -- A view that fails to open lets go before new() returns: new() reports that, not on_close.
      if self.view and not self.ended and self.on_close then
        local ok, close_err = pcall(self.on_close)
        if not ok then
          require("duet.log").error("review: on_close failed: %s", close_err)
        end
      end
      for _, fn in ipairs(self.end_fns) do
        local ok, end_err = pcall(fn)
        if not ok then
          require("duet.log").error("review: on_end failed: %s", end_err)
        end
      end
    end,
  })
  if not view then
    return nil, err
  end
  self.view = view
  by_view[view] = self
  return self
end

---Let other reviews of the same annotation store open, or not (duet.review.ViewOpts.exclusive),
---e.g. once the agent that asked for this one stops waiting.
---@param on boolean
function ReviewSession:set_exclusive(on)
  self.view:set_exclusive(on)
end

---Replace what `q` and `O` do with the annotations from now on, e.g. send them as a prompt
---once the agent that asked for the review stops waiting.
---@param fn fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
function ReviewSession:set_on_submit(fn)
  vim.validate("fn", fn, "function")
  self.on_submit = fn
end

---Call `fn` once the view goes away, however it does (`q`, `Q`, its tab closed).
---@param fn fun()
function ReviewSession:on_end(fn)
  vim.validate("fn", fn, "function")
  table.insert(self.end_fns, fn)
end

---Stop calling `on_close`: the owner no longer needs to hear that the view went away.
function ReviewSession:clear_on_close()
  self.on_close = nil
end

---Clear `store` and draw every view of it again.
---@param store duet.Store
local function clear(store)
  local cleared, clear_err = store:clear()
  if not cleared then
    notify(clear_err or "review: cannot clear the annotations", vim.log.levels.WARN)
  end
  require("duet.review.ui").redraw_store(store)
end

---Hand the annotations to `on_submit`; once it takes them, the store is cleared. With
---`final`, the view closes first, so what `on_submit` shows (e.g. the agent's terminal, when
---it starts) is in the tab the user goes back to.
---@private
---@param final boolean
---@return boolean ok
function ReviewSession:hand_over(final)
  local store = self.view.store
  if self.view.annotator then
    -- An edit of the file's own buffer moves its annotations once TextChanged comes: maybe
    -- not yet (e.g. `q` typed right after the edit).
    self.view.annotator:sync_all()
  end
  local annotations = store and store:list() or {}
  local text = require("duet.review.format").format(annotations)
  -- close() says why it cannot close. `ended` first: closing calls on_teardown.
  if final then
    self.ended = true
    if not self.view:close() then
      self.ended = false
      return false
    end
  end
  local called, ok, err = pcall(self.on_submit, text, annotations, { final = final, session = self })
  if not called then
    ok, err = nil, "review: submitting failed: " .. tostring(ok)
  end
  if not ok then
    local kept = final and #annotations > 0 and ("; the annotations are kept: " .. self:reopen_hint()) or ""
    notify((err or "review: submitting failed") .. kept, vim.log.levels.ERROR)
    return false
  end
  if store and #annotations > 0 then
    clear(store)
  end
  return true
end

---How to open the review again, for messages: `reopen`, and the repository when the current
---directory is in another one (a command such as `:Duet review` reads the current directory).
---@return string
function ReviewSession:reopen_hint()
  local root = self.view.source.root
  if require("duet.terminal").root() == root then
    return self.reopen
  end
  return ("%s (from %s)"):format(self.reopen, root)
end

---Close the view and submit the annotations (`q`). When `on_submit` fails, the annotations
---are kept: the review of the same scope shows them again.
function ReviewSession:submit()
  if self.closed then
    return
  end
  self:hand_over(true)
end

---Submit the annotations and keep the view open (`O`): its annotations are cleared. When
---`on_submit` fails, they are kept.
function ReviewSession:flush()
  if self.closed then
    return
  end
  self:hand_over(false)
end

---Throw the annotations away and close the view (`Q`); with annotations, ask first.
function ReviewSession:discard()
  if self.closed then
    return
  end
  local store = self.view.store
  local count = store and store:count() or 0
  local function finish()
    if self.closed then
      return
    end
    -- Closed first: a review that cannot close (close() says why) keeps its annotations.
    self.ended = true
    if not self.view:close() then
      self.ended = false
      return
    end
    if store then
      clear(store)
    end
    if self.on_discard then
      self.on_discard()
    end
  end
  if count == 0 then
    return finish()
  end
  local prompt = ("Discard %d annotation%s?"):format(count, count == 1 and "" or "s")
  vim.ui.select({ "Discard", "Keep reviewing" }, { prompt = prompt }, function(choice)
    if choice == "Discard" then
      finish()
    end
  end)
end

---The session of the review in `tab` (default: the current one), if any.
---@param tab? integer
---@return duet.review.ReviewSession|nil
function M.current(tab)
  local ui = package.loaded["duet.review.ui"]
  local view = ui and ui.current(tab)
  local session = view and by_view[view]
  return session and not session.closed and session or nil
end

---A status line component for a review's tab (|:Duet-diff| and |:Duet-review|): its scope,
---the current file of how many and the number of annotations, e.g.
---`main...HEAD (2 commits)  2/5  3 annotations`; "" outside a review. `%` is escaped for
---'statusline'.
---@return string
function M.statusline()
  -- No review is open while the view's module is not loaded: it stays so.
  local ui = package.loaded["duet.review.ui"]
  local view = ui and ui.current()
  if not view then
    return ""
  end
  local status = view:status()
  local parts = { status.label }
  if status.total and status.total > 0 then
    parts[#parts + 1] = ("%s/%d"):format(status.index or "-", status.total)
  end
  local n = status.annotations
  parts[#parts + 1] = ("%d annotation%s"):format(n, n == 1 and "" or "s")
  return (table.concat(parts, "  "):gsub("%%", "%%%%"))
end

---The place of an annotation: a new one there replaces it (see duet.Store.add()).
---@param a duet.Annotation
---@return string
local function place(a)
  return table.concat({ a.file, tostring(a.file_level), a.side or "", tostring(a.start_line or "") }, "\0")
end

---Put `annotations` back into `store`, e.g. after sending them failed, but not at a place
---annotated again since: the newer one stays. Every view of the store is drawn again.
---@param store duet.Store
---@param annotations duet.Annotation[]
---@return integer skipped how many were left out
local function restore(store, annotations)
  local taken, skipped = {}, 0
  for _, a in ipairs(store:list()) do
    taken[place(a)] = true
  end
  for _, a in ipairs(annotations) do
    local _, err
    if taken[place(a)] then
      skipped = skipped + 1
    else
      _, err = store:add({
        file = a.file,
        file_level = a.file_level,
        side = a.side,
        start_line = a.start_line,
        end_line = a.end_line,
        text = a.text,
      })
    end
    if err then
      require("duet.log").warn("review: cannot put back an annotation: %s", err)
    end
  end
  require("duet.review.ui").redraw_store(store)
  return skipped
end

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
      notify("review: sending the annotations failed: " .. tostring(err), vim.log.levels.ERROR)
      done()
    end
  end
  outbox[#outbox + 1] = step
  if #outbox == 1 then
    run(step)
  end
end

---Send the annotations to the agent as a prompt: the `review.header` option, a blank line
---and their revdiff format. Without annotations nothing is sent. For `O` (not final), the
---agent starts hidden when it does not run, so the review's tab is not split. When the send
---fails later, the annotations are put back into the review's store, unless the text was pasted
---into the agent's input box but not submitted (it is asking something): then they are there,
---and the message says Enter there sends them. With `agent_of`, they
---go to the session it gives (nil and an error: the send fails), which must be running.
---@param text string
---@param annotations duet.Annotation[]
---@param info duet.review.SubmitInfo
---@param agent_of? fun(): duet.Session|nil, string|nil
---@return boolean|nil ok
---@return string|nil err
local function send_annotations(text, annotations, info, agent_of)
  if #annotations == 0 then
    notify("review: no annotations, nothing sent")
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
  local header = require("duet.config").get().review.header
  local prompt = (header and header ~= "") and (header .. "\n\n" .. text) or text
  local session = info.session
  local store = session.view.store
  local n = #annotations
  ---@param err? string
  ---@param send_info? duet.SendInfo
  local function report(err, send_info)
    if not err then
      if not info.final then
        notify(("review: sent %d annotation%s to the agent"):format(n, n == 1 and "" or "s"))
      end
      return
    end
    if send_info and send_info.pasted then
      -- Put back, they would show again in the next review while the agent gets them too.
      notify(
        ("review: %s; the annotations are in its input box: press Enter there to send them"):format(err),
        vim.log.levels.WARN
      )
      return
    end
    local skipped = store and restore(store, annotations) or n
    local where = session.closed and (session:reopen_hint() .. " to see them") or "they are back in the review"
    if not store then
      where = "they are lost"
    elseif skipped > 0 then
      where = ("%s (%d not put back: their places have newer annotations)"):format(where, skipped)
    end
    notify(("review: sending the annotations failed: %s; %s"):format(err, where), vim.log.levels.ERROR)
  end
  local opts = {
    session = bound,
    -- Never throws: a send waiting in in_order() runs it.
    on_done = function(err, send_info)
      local ok, report_err = pcall(report, err, send_info)
      if not ok then
        require("duet.log").error("review: reporting the send failed: %s", report_err)
        notify("review: sending the annotations: " .. tostring(report_err), vim.log.levels.ERROR)
      end
    end,
  }
  local function send(done)
    local called, ok, send_err = pcall(require("duet").send, prompt, opts)
    if not called then
      ok, send_err = nil, "review: " .. tostring(ok)
    end
    -- The next send may go as soon as this one is queued (or failed).
    done()
    if not ok then
      opts.on_done(send_err)
    end
  end
  if info.final then
    if not outbox[1] then
      return require("duet").send(prompt, opts)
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
---`review.header` option, a blank line and their revdiff format, to the agent of the current
---tab's project, started when it does not run. Without annotations nothing is sent. For `O`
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
---or exited), the send fails and the annotations are kept.
---@param agent_of fun(): duet.Session|nil, string|nil
---@return fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
function M.send_review_to(agent_of)
  vim.validate("agent_of", agent_of, "function")
  return function(text, annotations, info)
    return send_annotations(text, annotations, info, agent_of)
  end
end

---Resolve `spec` and open its review session, which sends the annotations to the agent.
---@param spec duet.review.Spec
local function start(spec)
  require("duet.review.source").resolve(spec, function(source, err)
    if not source then
      return notify(err or "review: cannot resolve the review", vim.log.levels.ERROR)
    end
    local _, open_err = ReviewSession.new({
      source = source,
      spec = spec,
      on_submit = M.send_review,
      reopen = ("open it again with :%s"):format(require("duet.review.args").command("Duet review", spec)),
    })
    if open_err then
      notify(open_err, vim.log.levels.ERROR)
    end
  end)
end

---`:Duet review [base] [against] [flags]`: the arguments of |:Duet-diff|; without refs or
---`--staged`, the smart default (duet.review.args.smart_default()) picks the scope, or asks.
---`q` sends the annotations to the agent. Errors are shown.
---@param args string[]
---@return boolean|nil ok
---@return string|nil err
function M.cmd_review(args)
  local review_args = require("duet.review.args")
  local spec, err = review_args.parse(args, "review")
  if not spec then
    return nil, err
  end
  -- `R` resolves the spec again, from this directory.
  spec.cwd = vim.fn.getcwd()
  if spec.base or spec.staged or spec.worktree then
    start(spec)
    return true
  end
  require("duet.review.source").repo_state(spec.cwd, {
    untracked = spec.untracked,
    files = spec.files,
    include = spec.include,
    exclude = spec.exclude,
  }, function(state, state_err)
    if not state then
      return notify(state_err or "review: cannot read the repository", vim.log.levels.ERROR)
    end
    local pick, pick_err = review_args.smart_default(state)
    if not pick then
      return notify(pick_err or "review: no default scope", vim.log.levels.ERROR)
    end
    if pick.fields then
      return start(vim.tbl_extend("force", spec, pick.fields))
    end
    vim.ui.select(pick.ask, {
      prompt = "Review what?",
      format_item = function(choice)
        return choice.label
      end,
    }, function(choice)
      if choice then
        start(vim.tbl_extend("force", spec, choice.fields))
      end
    end)
  end)
  return true
end

return M
