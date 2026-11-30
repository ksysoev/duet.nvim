---@brief A review session: a review view (duet.review.ui) and what becomes of its annotations.
--- The session maps `q` (submit: hand the annotations to `on_submit` and close), `Q` (discard
--- them and close, after asking when there are some) and `O` (hand them over now and keep
--- reviewing) on the view's panel and diff buffers. What submitting does is the owner's:
--- |:Duet-review| sends them to the agent as a prompt; the agent-initiated review (#21) will
--- answer its tool call. The annotations go out in the revdiff format (duet.review.format).

local format = require("duet.review.format")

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

---@class duet.review.ReviewSession
---@field view duet.review.View
---@field closed boolean the view is closed: the session ignores further calls
---@field private on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---@field private on_discard? fun()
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
  local self = setmetatable({ closed = false, on_submit = opts.on_submit, on_discard = opts.on_discard }, ReviewSession)
  local view, err = require("duet.review.ui").open(opts.source, {
    spec = opts.spec,
    renderer = opts.renderer,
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
    end,
  })
  if not view then
    return nil, err
  end
  self.view = view
  by_view[view] = self
  return self
end

---Hand the annotations to `on_submit`; once it takes them, the store is cleared.
---@private
---@param final boolean
---@return boolean ok
function ReviewSession:hand_over(final)
  local store = self.view.store
  local annotations = store and store:list() or {}
  local text = format.format(annotations)
  local called, ok, err = pcall(self.on_submit, text, annotations, { final = final, session = self })
  if not called then
    ok, err = nil, "review: submitting failed: " .. tostring(ok)
  end
  if not ok then
    notify(err or "review: submitting failed", vim.log.levels.ERROR)
    return false
  end
  if store and #annotations > 0 then
    local cleared, clear_err = store:clear()
    if not cleared then
      notify(clear_err or "review: cannot clear the annotations", vim.log.levels.WARN)
    end
  end
  return true
end

---Submit the annotations and close the view (`q`). When `on_submit` fails, the view and the
---annotations are kept.
function ReviewSession:submit()
  if self.closed then
    return
  end
  if self:hand_over(true) then
    self.view:close()
  end
end

---Submit the annotations and keep the view open (`O`): its annotations are cleared.
function ReviewSession:flush()
  if self.closed then
    return
  end
  if self:hand_over(false) then
    self:redraw()
  end
end

---Draw the annotations and the panel's counts again, e.g. once the store changed.
function ReviewSession:redraw()
  if self.closed then
    return
  end
  if self.view.annotator then
    self.view.annotator:render()
  end
  self.view:render()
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
    if store then
      local cleared, clear_err = store:clear()
      if not cleared then
        notify(clear_err or "review: cannot clear the annotations", vim.log.levels.WARN)
      end
    end
    if self.view:close() and self.on_discard then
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

---Put `annotations` back into `store`, e.g. after sending them failed.
---@param store duet.Store
---@param annotations duet.Annotation[]
local function restore(store, annotations)
  for _, a in ipairs(annotations) do
    local _, err = store:add({
      file = a.file,
      file_level = a.file_level,
      side = a.side,
      start_line = a.start_line,
      end_line = a.end_line,
      text = a.text,
    })
    if err then
      require("duet.log").warn("review: cannot put back an annotation: %s", err)
    end
  end
end

---Send the annotations to the agent as a prompt: the `review.header` option, a blank line
---and their revdiff format. Without annotations nothing is sent. When the send fails later,
---the annotations are put back into the review's store.
---@param text string
---@param annotations duet.Annotation[]
---@param info duet.review.SubmitInfo
---@return boolean|nil ok
---@return string|nil err
local function send_review(text, annotations, info)
  if #annotations == 0 then
    notify("review: no annotations, nothing sent")
    return true
  end
  local header = require("duet.config").get().review.header
  local prompt = (header and header ~= "") and (header .. "\n\n" .. text) or text
  local session = info.session
  local store = session.view.store
  return require("duet").send(prompt, {
    on_done = function(err)
      if not err then
        return
      end
      if store then
        restore(store, annotations)
        session:redraw()
      end
      notify(
        ("review: sending the annotations failed: %s; they are back in the review%s"):format(
          err,
          session.closed and " (:Duet review opens it again)" or ""
        ),
        vim.log.levels.ERROR
      )
    end,
  })
end

---Resolve `spec` and open its review session, which sends the annotations to the agent.
---@param spec duet.review.Spec
local function start(spec)
  require("duet.review.source").resolve(spec, function(source, err)
    if not source then
      return notify(err or "review: cannot resolve the review", vim.log.levels.ERROR)
    end
    local _, open_err = ReviewSession.new({ source = source, spec = spec, on_submit = send_review })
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
  if spec.base or spec.staged then
    start(spec)
    return true
  end
  require("duet.review.source").repo_state(spec.cwd, function(state, state_err)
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
