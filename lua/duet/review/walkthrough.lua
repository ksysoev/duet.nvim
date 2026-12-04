---@brief A walkthrough on a review view (|duet-tools-walkthrough|): the agent's tour of its
--- changes (duet.review.walkthrough.model) shown on a review session (duet.review.session) of
--- them. The panel lists the overview, the groups and their steps in the order given; the view's
--- description shows the overview, or the current step. The step keys
--- (|duet-config-review-walkthrough|, `]s` and `[s` by default) move through the steps, each
--- showing its file at its range, highlighted (DuetWalkthroughRange); `<CR>` on a panel entry
--- goes to it, and `r` marks a step reviewed. Annotations are the review's, handed over as any
--- review's are (the session's `q`, `Q`, `O`).

local M = {}

local ns = vim.api.nvim_create_namespace("duet.walkthrough")

local function define_highlights()
  for group, link in pairs({
    DuetWalkthroughRange = "Visual",
    DuetWalkthroughGroup = "Title",
    DuetWalkthroughFocus = "WarningMsg",
    DuetWalkthroughSkim = "Comment",
  }) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---Open `walk` on a review session made from `opts` (duet.review.SessionOpts: the source, the
---owner's hooks, …), with the walkthrough's outline, description and keys.
---@param walk duet.walkthrough.Walkthrough
---@param opts duet.review.SessionOpts
---@return duet.review.ReviewSession|nil session
---@return string|nil err
function M.open(walk, opts)
  local model = require("duet.review.walkthrough.model")
  local util = require("duet.util")
  define_highlights()
  local steps = model.steps(walk)
  -- Where the walkthrough is: 0 the overview, k the k-th step of `steps`.
  local pos = 0
  -- The steps marked reviewed, by their position.
  local reviewed = {} ---@type table<integer, true>
  local entries, kinds = model.outline(walk, reviewed)
  local session ---@type duet.review.ReviewSession|nil
  -- The highlight of the current step's range: its buffer and extmark.
  local shown ---@type { buf: integer, id: integer }|nil

  local function clear()
    if shown and vim.api.nvim_buf_is_valid(shown.buf) then
      pcall(vim.api.nvim_buf_del_extmark, shown.buf, ns, shown.id)
    end
    shown = nil
  end

  ---Mark the range of `step` in the diff window of its side, once it shows the step's file.
  ---(Where a step's markers in the diff would go too.)
  ---@param step duet.walkthrough.Step
  local function mark(step)
    clear()
    -- Again each time: a :colorscheme clears them.
    define_highlights()
    local line = step.line
    if not (session and line) then
      return
    end
    local win = session.view:windows()[step.side == "-" and "old" or "new"]
    if not (win and vim.api.nvim_win_is_valid(win)) then
      return
    end
    -- The buffers of both renderers hold the file's lines, line for line (codediff's fillers
    -- are virtual lines).
    local buf = vim.api.nvim_win_get_buf(win)
    local count = vim.api.nvim_buf_line_count(buf)
    local first = math.min(line, count)
    local last = math.min(step.end_line or line, count)
    local id = vim.api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {
      end_row = last,
      end_col = 0,
      hl_group = "DuetWalkthroughRange",
      hl_eol = true,
      -- Above the diff's highlights.
      priority = 200,
    })
    shown = { buf = buf, id = id }
  end

  ---Go to position `p`: make its entry current, describe it and, for a step on a file, show the
  ---file at its range.
  ---@param p integer
  local function go(p)
    if not session or session.closed then
      return
    end
    pos = p
    local view = session.view
    view:set_current(model.entry_of(kinds, p))
    view:set_description(model.description(walk, p))
    local step = steps[p]
    if not (step and step.file) then
      clear()
      return
    end
    ---@cast step -?
    view:show(step.file, step.side, step.line, function(ok)
      if ok and pos == p then
        mark(step)
      end
    end)
  end

  ---Move `delta` steps (1 or -1), without wrapping: before the first step is the overview.
  ---@param delta integer
  local function move(delta)
    local p = pos + delta
    if p > #steps then
      util.notify("walkthrough: this is the last step")
    elseif p < 0 then
      util.notify("walkthrough: this is the overview")
    else
      go(p)
    end
  end

  ---The outline again, with the reviewed marks, its current entry the one of `pos`; with
  ---`keep_cursor`, the panel's cursor stays on the entry it is on.
  ---@param on_select fun(index: integer)
  ---@param keep_cursor boolean
  local function redraw(on_select, keep_cursor)
    ---@cast session -? -- a key runs on an open session
    entries, kinds = model.outline(walk, reviewed)
    session.view:set_outline(
      { entries = entries, current = model.entry_of(kinds, pos), on_select = on_select },
      { keep_cursor = keep_cursor }
    )
  end

  local function on_select(index)
    local kind = kinds[index]
    if kind then
      go(model.position_of(walk, kind))
    end
  end

  ---Mark the step under the panel's cursor (else the current one) reviewed, or not; once the
  ---current step is reviewed, go to the next one.
  local function toggle()
    if not session then
      return
    end
    local target
    if vim.api.nvim_get_current_win() == session.view:panel_window() then
      -- In the panel: the step under its cursor, none on the overview or a group.
      local index = session.view:entry_under_cursor()
      local kind = index and kinds[index]
      target = kind and kind.kind == "step" and kind.step or nil
    elseif pos > 0 then
      target = pos
    end
    if not target then
      util.notify("walkthrough: no step here to mark reviewed")
      return
    end
    reviewed[target] = (not reviewed[target]) or nil
    -- Another step than the current one (the panel's cursor on it): the cursor stays there.
    redraw(on_select, target ~= pos)
    if reviewed[target] and target == pos and pos < #steps then
      go(pos + 1)
    end
  end

  local keys = require("duet.config").get().review.walkthrough
  local err
  session, err = require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", opts, {
    outline = { entries = entries, current = 1, on_select = on_select },
    description = model.description(walk, 0),
    keys = vim.list_extend(vim.list_extend({}, opts.keys or {}), {
      {
        lhs = keys.next_step,
        desc = "next step of the walkthrough",
        run = function()
          move(1)
        end,
      },
      {
        lhs = keys.prev_step,
        desc = "previous step of the walkthrough (before the first: the overview)",
        run = function()
          move(-1)
        end,
      },
      {
        lhs = "r",
        desc = "mark the step reviewed (or not); once reviewed, go to the next one",
        run = toggle,
      },
    }),
  }))
  if not session then
    return nil, err
  end
  session:on("ended", clear)
  return session
end

return M
