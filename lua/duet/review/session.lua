---@brief A review session: a review view (duet.review.ui) and what becomes of its annotations.
--- The session maps `q` (submit: hand the annotations to `on_submit` and close), `Q` (discard
--- them and close, after asking when there are some) and `O` (hand them over now and keep
--- reviewing) on the view's panel and diff buffers. What submitting does is the owner's
--- `on_submit`, the one decider: |:Duet-review| and |:Duet-annotate| send them to the agent as a
--- prompt (duet.review.deliver); the agent's review (duet.review.waiting) answers its tool call or
--- hook. The annotations go out in the revdiff format (duet.review.format). What became of them
--- and of the view, owners hear through events (ReviewSession:on()); the review history
--- (duet.history) is one such listener. A session reviews a source, or a document
--- (duet.review.document) without a diff. `q` and `Q` close the view first, then hand the
--- annotations over or clear them: a view that cannot close keeps them. |:Duet-review| and
--- |:Duet-annotate| ask to resume saved annotations (open_resumable()); the agent's reviews
--- never ask.

local util = require("duet.util")
local M = {}

---@alias duet.review.SessionEvent
---| "handed" # `q` or `O` gave the annotations to `on_submit`: duet.review.HandedEvent
---| "discarded" # `Q` closed the view and cleared the annotations: duet.review.DiscardedEvent
---| "closed" # the view went away without `q` or `Q`, e.g. its tab closed with `:tabclose`;
---never when new() fails (nor "ended")
---| "shown" # the view has shown a file: duet.review.ShownEvent (e.g. an owner's marks drawn on it)
---| "relined" # the sides of the file shown may pair other lines (an edit of its own buffer, the
---file read again, another 'diffopt' or 'fillchars'), after the annotations' text is padded again:
---duet.review.RelinedEvent (e.g. an owner's pad drawn again); the view owns its triggers
---| "ended" # the view went away, however it did (after "closed"); on `q` and `Q` it comes before
---"handed" and "discarded", since the view closes first: not the last event

---@class duet.review.ShownEvent
---@field path string the file shown (a listed file's path)

---@class duet.review.RelinedEvent
---@field path string the file shown (a listed file's path)
---@field buf? integer the shown buffer that changed, nil for none (another 'diffopt' or 'fillchars')
---@field typed boolean `buf` changed (TextChanged, InsertLeave): false only when the file was read
---again (FileChangedShellPost). A reading may come as a typed one too: |:checktime| of the current
---buffer triggers TextChanged after it, `:edit!` only that (extmarks keep their rows)

---@class duet.review.HandedEvent
---@field final boolean `q` (the view is closed), not `O`
---@field ok boolean `on_submit` took the annotations (they are cleared next)
---@field err? string why it did not
---@field text string their revdiff format, "" for none
---@field annotations duet.Annotation[]

---@class duet.review.DiscardedEvent
---@field text string the revdiff format of the annotations discarded, "" for none
---@field annotations duet.Annotation[]

---@class duet.review.SubmitInfo
---@field final boolean true for `q` (the view closes), false for `O` (it stays open)
---@field session duet.review.ReviewSession

---@class duet.review.SessionOpts
---@field source? duet.review.SourceLike what to review
---@field document? duet.review.Document a document to review instead of `source`, without a diff
---(|duet-review-document|): its source, its renderer (duet.review.render.document) unless
---`renderer` is given, and no file panel
---@field spec? duet.review.Spec what `source` was resolved from: `R` resolves it again
---@field renderer? duet.RendererFactory default: the native renderer
---@field on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---takes the annotations (`text` is their revdiff format, "" for none); returns true, or nil and
---an error: then the view and the annotations are kept
---@field description? string shown in the view's panel, under the label (see duet.review.ViewOpts)
---@field description_markdown? boolean the description's markdown drawn (see duet.review.ViewOpts)
---@field panel? boolean false: the view has no file panel (see duet.review.ViewOpts.panel)
---@field outline? duet.review.Outline listed in the panel in place of the files (see
---duet.review.ViewOpts.outline; View:set_outline() changes it)
---@field reopen? string how to open the review again, for messages (default "open the review again")
---@field exclusive? boolean no other review of the same annotation store opens with this one
---(see duet.review.ViewOpts.exclusive; set_exclusive() changes it)
---@field guard_ms? integer for this long after opening, every key typed in the review's tab
---(`q`, `Q`, `O`, the view's own and any other) is ignored, with one notice, e.g. keys typed for
---the window the review took the focus from (0 or nil: none; duet.review.ViewOpts.guard_ms)
---@field agent? fun(): string|nil the name of the agent the annotations go to, for the review
---history (|duet-review-history|; nil: "none")
---@field read_only? boolean saved with each entry of the review history, so a resend
---words the annotations as the owner did (a `read_only` explanation)
---@field kind? duet.history.Kind saved with each entry of the review history, so `:Duet history`
---labels it (a plan review, an explanation; nil: a review)
---@field side_conversation? fun(): string|nil, duet.Session|nil with it, `c` asks about a line, the lines selected, a
---file or an entry of the owner's outline in a side conversation (duet.review.conversation), which ends with the review; it gives the
---name of the agent to ask, when the conversation starts (nil: the default), and that agent's own session, whose
---conversation the side one starts with a copy of when it can (duet.terminal.start_side()'s `fork`)
---@field side_description? string the review's description for the agent of the side conversation
---(default: `description`, which may be worded for the user, e.g. with keys)
---@field keys? duet.review.ExtraKey[] more keys of the owner on the view, after the session's own (see
---duet.review.ViewOpts.keys), e.g. an explanation's step keys

---@class duet.review.ReviewSession
---@field view duet.review.View
---@field closed boolean the view is closed: the session ignores further calls
---@field private on_submit fun(text: string, annotations: duet.Annotation[], info: duet.review.SubmitInfo): boolean|nil, string|nil
---@field private listeners table<duet.review.SessionEvent, { fn: fun(event?: table) }[]> one entry per on()
---@field package ended? boolean `q` or `Q` closes the view: "closed" is not emitted
---@field private agent_of? fun(): string|nil
---@field private read_only? boolean
---@field private kind? duet.history.Kind
---@field private conversation? duet.review.Conversation
---@field reopen string how to open the review again, for messages
local ReviewSession = {}
ReviewSession.__index = ReviewSession
M.ReviewSession = ReviewSession

-- The open sessions, by their view.
---@type table<duet.review.View, duet.review.ReviewSession>
local by_view = {}

---Open a review of `opts.source` in a new tab, with the session's keys.
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil
---@return string|nil err
function ReviewSession.new(opts)
  local doc = opts.document
  if doc then
    local document = require("duet.review.document")
    local doc_err = document.check(doc)
    if doc_err then
      return nil, "review: " .. doc_err
    end
    opts = vim.tbl_extend("force", opts, {
      source = document.source(doc),
      renderer = opts.renderer or require("duet.review.render.document").factory({
        title = doc.title,
        filetype = document.filetype(doc),
      }),
      panel = false,
    })
  end
  if not opts.source then
    return nil, "review: nothing to review"
  end
  vim.validate("opts.kind", opts.kind, function(k)
    return k == nil or require("duet.history").is_kind(k)
  end, 'nil, "review", "plan" or "explain"')
  local self = setmetatable({
    closed = false,
    on_submit = opts.on_submit,
    agent_of = opts.agent,
    read_only = opts.read_only,
    kind = opts.kind,
    listeners = { handed = {}, discarded = {}, closed = {}, shown = {}, relined = {}, ended = {} },
    reopen = opts.reopen or "open the review again",
  }, ReviewSession)
  -- The review history: every handover and discard that had annotations.
  self:on("handed", function(e)
    self:record(e.ok and (e.final and "submit" or "flush") or "failed", e.text)
  end)
  self:on("discarded", function(e)
    self:record("discard", e.text)
  end)
  local ui = require("duet.review.ui")
  -- Opened here, so the store is the session's to decide about before the view opens; when it
  -- cannot be read, the view opens without one and its annotation keys say why.
  local store, store_err = ui.open_store(opts.source)
  local lhs = require("duet.review.keys").lhs
  local view, err = ui.open(opts.source, {
    store = store,
    store_error = store_err,
    spec = opts.spec,
    renderer = opts.renderer,
    description = opts.description,
    description_markdown = opts.description_markdown,
    panel = opts.panel,
    outline = opts.outline,
    exclusive = opts.exclusive,
    guard_ms = opts.guard_ms,
    keys = vim.list_extend({
      {
        lhs = lhs.submit,
        desc = "submit the annotations and close the review",
        run = function()
          self:submit()
        end,
      },
      {
        lhs = lhs.discard,
        desc = "discard the annotations and close the review",
        run = function()
          self:discard()
        end,
      },
      {
        lhs = lhs.flush,
        desc = "submit the annotations now and keep reviewing",
        run = function()
          self:flush()
        end,
      },
      opts.side_conversation and self:ask_key() or nil,
    }, opts.keys or {}),
    on_shown = function(_, path)
      self:emit("shown", { path = path })
    end,
    on_relined = function(_, path, info)
      self:emit("relined", { path = path, buf = info.buf, typed = info.typed })
    end,
    on_teardown = function(v)
      self.closed = true
      by_view[v] = nil
      -- A view that fails to open lets go before new() returns: new() reports that, no event.
      if not self.view then
        return
      end
      if not self.ended then
        self:emit("closed")
      end
      self:emit("ended")
    end,
  })
  if not view then
    return nil, err
  end
  self.view = view
  by_view[view] = self
  if opts.side_conversation then
    self.conversation = require("duet.review.conversation").Conversation.new({
      agent = opts.side_conversation,
      root = view:root(),
      title = function()
        return view:title()
      end,
      description = opts.side_description or opts.description,
      whole_text = opts.source.whole_text and opts.source:whole_text() or nil,
    })
    self:on("ended", function()
      self:end_conversation()
    end)
  end
  return self
end

---The key that asks a question in the review's side conversation (`c`).
---@private
---@return duet.review.ExtraKey
function ReviewSession:ask_key()
  ---@param visual boolean
  local function run(visual)
    self.view:ask(visual, function(question)
      -- It comes a turn after its input: the review may have closed since, and nothing would
      -- end a conversation started now.
      if not self.closed then
        self.conversation:ask(question)
      end
    end)
  end
  return {
    lhs = require("duet.review.keys").lhs.ask,
    desc = "ask about the line in a side conversation (Visual mode: the lines selected)",
    run = function()
      run(false)
    end,
    visual = function()
      run(true)
    end,
  }
end

---End the review's side conversation, if it has one: its agent is stopped. A review that stays
---open can start another one.
function ReviewSession:end_conversation()
  if self.conversation then
    self.conversation:stop()
  end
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

---Call `fn` on each `event` from now on, after the listeners added before it: "handed" and
---"discarded" with their duet.review.HandedEvent or duet.review.DiscardedEvent, "shown" and
---"relined" with a duet.review.ShownEvent or duet.review.RelinedEvent, "closed" and "ended"
---(once each, as the view goes) with none. An error in `fn` is shown and logged; the
---other listeners still run. An unknown `event` is a programmer error: it throws.
---@param event duet.review.SessionEvent
---@param fn fun(event?: table)
---@return fun() off stop calling `fn` (e.g. the owner no longer needs to hear it), at once: also
---during an emit, where a listener stopped by an earlier one does not run
function ReviewSession:on(event, fn)
  local list = self.listeners[event]
  assert(list, ("review: no session event %s"):format(vim.inspect(event)))
  vim.validate("fn", fn, "function")
  -- An entry of its own, so off() stops this registration only, also of a function added twice.
  local entry = { fn = fn }
  table.insert(list, entry)
  return function()
    for i, e in ipairs(list) do
      if e == entry then
        table.remove(list, i)
        return
      end
    end
  end
end

---Call the listeners of `event`, in order, each under pcall: one that fails is shown and
---logged, and the others still run.
---@package
---@param event duet.review.SessionEvent
---@param data? table
function ReviewSession:emit(event, data)
  local list = self.listeners[event]
  -- A copy: a listener may stop listening (or add one) while they run. One stopped by an
  -- earlier listener of this event does not run; one added does not run this time.
  for _, entry in ipairs(vim.list_extend({}, list)) do
    if vim.tbl_contains(list, entry) then
      local ok, err = pcall(entry.fn, data)
      if not ok then
        local line = util.error_line(("review: a %s listener failed"):format(event), err)
        require("duet.log").error("%s", line)
        util.notify(line, vim.log.levels.ERROR)
      end
    end
  end
end

---Clear `handed`, the annotations of `view` handed over or discarded, and only those: one another
---editor saved meanwhile stays (every view of them is drawn again); say so when it fails.
---@param view duet.review.View
---@param handed duet.Annotation[]
local function clear(view, handed)
  local cleared, clear_err = view:clear_annotations(handed)
  if not cleared then
    util.notify(clear_err or "review: cannot clear the annotations", vim.log.levels.WARN)
  end
end

---Save the annotations handed over in the review history (duet.history), unless there are none
---or `history.enabled` is false. A failure is logged and shown, never raised.
---@package
---@param outcome duet.history.Outcome
---@param text string their revdiff text
---@param scope? string what was reviewed (default the view's title())
function ReviewSession:record(outcome, text, scope)
  if text == "" or not require("duet.config").get().history.enabled then
    return
  end
  local ok, path, err = pcall(function()
    local agent
    if self.agent_of then
      agent = self.agent_of()
    end
    return require("duet.history").record({
      root = self.view:root(),
      scope = scope or self.view:title(),
      agent = agent,
      outcome = outcome,
      text = text,
      read_only = self.read_only,
      kind = self.kind,
    })
  end)
  if not ok or not path then
    local line = ok and (err or "history: cannot save the review")
      or util.error_line("history: cannot save the review", path)
    require("duet.log").warn("%s", line)
    util.notify(line, vim.log.levels.WARN)
  end
end

---Start the review without the annotations saved in its store: they are cleared (every view of
---them is drawn again) and, once that worked, saved in the history as `discard`, with the
---review's label as the scope once the source has described itself.
---@package
function ReviewSession:start_fresh()
  local annotations = self.view:annotations() or {}
  local text = require("duet.review.format").format(annotations)
  local cleared, clear_err = self.view:clear_annotations(annotations)
  if not cleared then
    util.notify(clear_err or "review: cannot clear the annotations", vim.log.levels.WARN)
    return
  end
  self.view:describe(function(label)
    self:record("discard", text, label)
  end)
end

---Annotations from a revdiff file a review opens with (|:Duet-review| `--annotations`), or from
---the body of a review history file.
---@class duet.review.Preload
---@field name string the file as the user gave it, for messages
---@field records duet.AnnotationRecord[]
---@field scope? string a history file's scope (its front matter's; nil: none, or a revdiff file)

---Add the annotations of `preload` to the review's store (every view of it is drawn again), but
---not at a place that holds one already: that one stays. Say how many were added and left out.
---@package
---@param preload duet.review.Preload
function ReviewSession:preload(preload)
  local total = #preload.records
  if total == 0 then
    util.notify(("review: no annotations in %s"):format(preload.name), vim.log.levels.WARN)
    return
  end
  if preload.scope then
    -- What the history records as the scope: the view's title once the source has described
    -- itself. A mismatch only warns: the annotations go where their headers say.
    self.view:describe(function(title)
      if title ~= preload.scope then
        util.notify(
          ("review: %s was saved for %q, this review is %q; its annotations are added anyway"):format(
            preload.name,
            preload.scope,
            title
          ),
          vim.log.levels.WARN
        )
      end
    end)
  end
  local before = #(self.view:annotations() or {})
  local _, err = self.view:restore_annotations(preload.records)
  if err then
    util.notify(("review: cannot add the annotations of %s: %s"):format(preload.name, err), vim.log.levels.ERROR)
    return
  end
  local added = #(self.view:annotations() or {}) - before
  local msg = ("review: added %d annotation%s from %s"):format(added, added == 1 and "" or "s", preload.name)
  local left = total - added
  if left > 0 then
    -- Store:restore() leaves out a place a saved annotation holds and logs a record it cannot
    -- add; of two records of the file at one place, the later replaces the earlier (Store:add()).
    msg = msg .. ("; %d left out: a place taken, or not valid"):format(left)
  end
  util.notify(msg, left > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
end

---Hand the annotations to `on_submit`; once it takes them, they are removed from the store (only
---those: one another editor saved meanwhile stays). With
---`final`, the view closes first, so what `on_submit` shows (e.g. the agent's terminal, when
---it starts) is in the tab the user goes back to.
---@private
---@param final boolean
---@return boolean ok
function ReviewSession:hand_over(final)
  -- Synced with the edits of the file's own buffer (e.g. `q` typed right after one); none
  -- without a store.
  local annotations = self.view:annotations() or {}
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
    ok, err = nil, util.error_line("review: submitting failed", ok)
  end
  -- A copy of the annotations: the send keeps `annotations` to put them back after a failure.
  self:emit("handed", {
    final = final,
    ok = ok and true or false,
    err = err,
    text = text,
    annotations = vim.deepcopy(annotations),
  })
  if not ok then
    local kept = final and #annotations > 0 and ("; the annotations are kept: " .. self:reopen_hint()) or ""
    util.notify((err or "review: submitting failed") .. kept, vim.log.levels.ERROR)
    return false
  end
  if #annotations > 0 then
    clear(self.view, annotations)
  end
  return true
end

---How to open the review again, for messages: `reopen`, and the repository when the current
---directory is in another one (a command such as `:Duet review` reads the current directory).
---@return string
function ReviewSession:reopen_hint()
  local root = self.view:root()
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
  local count = self.view:status().annotations
  local function finish()
    if self.closed then
      return
    end
    -- Before the view closes, synced with the edits of the file's own buffer.
    local annotations = self.view:annotations() or {}
    -- Closed first: a review that cannot close (close() says why) keeps its annotations.
    self.ended = true
    if not self.view:close() then
      self.ended = false
      return
    end
    clear(self.view, annotations)
    self:emit("discarded", {
      text = require("duet.review.format").format(annotations),
      annotations = vim.deepcopy(annotations),
    })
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

---A status line component for a review's tab (|:Duet-review| and the agent's reviews): its scope,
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

---The name of the agent `:Duet review` and `:Duet annotate` send to: the current tab's, else
---the default one (duet.send starts it).
---@return string
local function target_agent()
  local session = require("duet.terminal").target()
  return session and session.agent.name or require("duet.config").get().agent
end

---`side_conversation` of a review the user asked for: the target_agent() of now, in the tab `q` goes
---back to. In the review's own tab no agent is visible, so it may name another one there. That agent's
---session is looked up when asked: it may start, or be restarted, while the review is open.
---@return fun(): string|nil, duet.Session|nil
local function ask_target()
  local terminal = require("duet.terminal")
  local asked, session = target_agent(), terminal.target()
  local root = session and session.root or terminal.root()
  return function()
    return asked, terminal.find(asked, root)
  end
end

---Open a review session the user asked for (|:Duet-review|, |:Duet-annotate|). When its
---annotation store holds saved annotations and no view of it is open, ask first: resume them,
---or start fresh (once the review has opened, they are cleared and then saved in the history
---as `discard`, unless a view of it opened while the question was up: a review that cannot open
---keeps them); cancelled, nothing opens. Errors after the question are shown. Once the session
---has opened (and started fresh), the annotations of `preload` are added.
---@param opts duet.review.SessionOpts
---@param preload? duet.review.Preload
---@return boolean|nil ok
---@return string|nil err the session could not open (only when nothing was asked)
local function open_resumable(opts, preload)
  local source = opts.source
  if not source and opts.document then
    local document = require("duet.review.document")
    -- A document that does not pass is new()'s to report.
    if not document.check(opts.document) then
      source = document.source(opts.document)
    end
  end
  local ui = require("duet.review.ui")
  local store = source and ui.open_store(source)
  local count = store and store:count() or 0
  if not store or count == 0 or ui.store_in_view(store) then
    local session, err = ReviewSession.new(opts)
    if not session then
      return nil, err
    end
    if preload then
      session:preload(preload)
    end
    return true
  end
  local resume = ("Resume %d annotation%s"):format(count, count == 1 and "" or "s")
  vim.ui.select({ "resume", "fresh" }, {
    prompt = ("This review has %d saved annotation%s:"):format(count, count == 1 and "" or "s"),
    format_item = function(item)
      return item == "resume" and resume or "Start fresh"
    end,
  }, function(choice)
    if not choice then
      return
    end
    -- Checked before the session opens (its own view holds the store then).
    local fresh = choice == "fresh"
    if fresh and ui.store_in_view(store) then
      -- A review of the same store opened while the question was up: its annotations stay.
      util.notify("review: the annotations are open in another review and were kept", vim.log.levels.WARN)
      fresh = false
    end
    local session, err = ReviewSession.new(opts)
    if not session then
      -- Nothing opened: the annotations stay, to resume or start fresh next time.
      return util.notify(err or "review: cannot open the review", vim.log.levels.ERROR)
    end
    if fresh then
      session:start_fresh()
    end
    if preload then
      session:preload(preload)
    end
  end)
  return true
end

---Resolve `spec` and open its review session, which sends the annotations to the agent.
---@param spec duet.review.Spec
---@param preload? duet.review.Preload annotations the review opens with
local function start(spec, preload)
  require("duet.review.source").resolve(spec, function(source, err)
    if not source then
      return util.notify(err or "review: cannot resolve the review", vim.log.levels.ERROR)
    end
    local _, open_err = open_resumable({
      source = source,
      spec = spec,
      on_submit = require("duet.review.deliver").send_review,
      agent = target_agent,
      side_conversation = ask_target(),
      reopen = ("open it again with :%s"):format(require("duet.review.args").command("Duet review", spec)),
    }, preload)
    if open_err then
      util.notify(open_err, vim.log.levels.ERROR)
    end
  end)
end

---Read the file `path` (relative to `cwd`, or absolute) for `--annotations`: a revdiff file, or
---a review history file (|duet-review-history|), told by its content, a first line `---` (a
---revdiff file starts with a header): its front matter is dropped and its body read as a revdiff
---file, with its scope kept for the warning of ReviewSession:preload().
---@param path string
---@param cwd string
---@return duet.review.Preload|nil
---@return string|nil err e.g. "review: no such file: …", or the file and why it does not parse
local function read_preload(path, cwd)
  local lines, abs = require("duet.review.document").read(path, cwd, "review")
  if not lines then
    return nil, abs
  end
  local text = table.concat(lines, "\n")
  local scope
  if lines[1] == "---" then
    -- The line ends document.read() dropped, back: the front matter ends with one.
    local entry, history_err = require("duet.history").parse(text .. "\n")
    if not entry then
      return nil, ("review: %s: history: %s"):format(abs, history_err)
    end
    text = entry.text
    scope = entry.scope ~= "" and entry.scope or nil
  end
  local records, err = require("duet.review.format").parse(text)
  if not records then
    return nil, ("review: %s: %s"):format(abs, err)
  end
  return { name = path, records = records, scope = scope }
end

---`:Duet review [base] [against] [flags]`: the arguments of duet.review.args; without refs or
---`--staged`, the smart default (duet.review.args.smart_default()) picks the scope, or asks.
---With `--annotations=<file>`, the review opens with the annotations of that revdiff file (or
---review history file), read before anything opens. `q` sends the annotations to the agent.
---Errors are shown.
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
  local preload
  if spec.annotations then
    local preload_err
    preload, preload_err = read_preload(spec.annotations, spec.cwd)
    if not preload then
      return nil, preload_err
    end
    -- Not part of the scope, nor of the command that opens the review again.
    spec.annotations = nil
  end
  if spec.base or spec.staged or spec.worktree then
    start(spec, preload)
    return true
  end
  require("duet.review.source").repo_state(spec.cwd, {
    untracked = spec.untracked,
    files = spec.files,
    include = spec.include,
    exclude = spec.exclude,
  }, function(state, state_err)
    if not state then
      return util.notify(state_err or "review: cannot read the repository", vim.log.levels.ERROR)
    end
    local pick, pick_err = review_args.smart_default(state)
    if not pick then
      return util.notify(pick_err or "review: no default scope", vim.log.levels.ERROR)
    end
    if pick.fields then
      return start(vim.tbl_extend("force", spec, pick.fields), preload)
    end
    vim.ui.select(pick.ask, {
      prompt = "Review what?",
      format_item = function(choice)
        return choice.label
      end,
    }, function(choice)
      if choice then
        start(vim.tbl_extend("force", spec, choice.fields), preload)
      end
    end)
  end)
  return true
end

---The title of a file a document review shows: its path relative to the project's root
---(terminal.root(), as the agent and the context name files), else its absolute path.
---@param path string
---@return string
local function document_title(path)
  return (util.relpath(path, require("duet.terminal").root()))
end

---`:Duet annotate [path]`: review a document (|duet-review-document|), the file at `path`
---(relative to the current directory, or absolute), else what the current window holds when it is
---a document window (duet.show), else what the code window's buffer holds, else (no code window)
---what the buffer a document hides holds, when the document took the tab's code window.
---`q` sends the annotations to the agent, as |:Duet-review| does. Errors are shown.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd_annotate(args, opts)
  -- The raw text, so a path may have spaces.
  local path = vim.trim(opts and opts.rest or table.concat(args, " "))
  local doc, reopen
  if path ~= "" then
    local lines, abs = require("duet.review.document").read(path, vim.fn.getcwd(), "annotate")
    if not lines then
      return nil, abs
    end
    ---@cast abs string
    doc = { title = document_title(abs), lines = lines, path = abs }
    reopen = "open it again with :Duet annotate " .. path
  else
    -- A document the agent showed (duet.show), in the current window, before the code window.
    -- Before duet.show loads there are none.
    local show = package.loaded["duet.show"]
    local win = vim.api.nvim_get_current_win()
    local cur_buf = vim.api.nvim_win_get_buf(win)
    -- A content document is one in any window (e.g. a split of the document window).
    local shown = show ~= nil and (show.is_document_window(win) or show.content_title(cur_buf) ~= nil)
    local buf = cur_buf
    if not shown then
      local code, found = util.code_window()
      if found then
        buf = vim.api.nvim_win_get_buf(code)
      else
        -- The file a document hides, when the document took the tab's code window.
        local hidden = util.hidden_code()
        if not hidden then
          return nil, "annotate: no buffer to annotate: give a path"
        end
        buf = hidden.buf
      end
    end
    local file = util.file_path(buf)
    local ft = vim.bo[buf].filetype
    doc = {
      -- A content document by its title; a file shown by its path, as for a code window.
      title = shown and show.content_title(buf) or (file and document_title(file)) or "untitled",
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      filetype = ft ~= "" and ft or nil,
      path = file,
    }
    -- The annotations are kept for the same text: the buffer's, not the file on disk.
    if shown and show.annotate_mapped(buf) then
      reopen = "open it again with `a` in the document"
    else
      reopen = "open it again with :Duet annotate in that buffer"
    end
  end
  return open_resumable({
    document = doc,
    on_submit = require("duet.review.deliver").send_review,
    agent = target_agent,
    side_conversation = ask_target(),
    reopen = reopen,
  })
end

return M
