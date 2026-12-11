-- Tests of duet.review.walkthrough.markers (issue #568) called directly, in a child Neovim: two
-- windows in diff mode stand for a review's, and the markers' target is a table of the test's,
-- with no walkthrough tool, view or review session. The marker lines of a step (its title, the
-- current step's attention and reason and wrapped note, a group's heading) and the blank lines
-- above the first line with the scroll sync that keeps the two windows in line there. The
-- walkthrough as a user sees it is in tests/e2e/test_walkthrough*.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: `_G.open(old, new, width)` puts buffers of the lines `old` and `new` side by side
-- in diff mode, the new window `width` columns wide, no sign, number or fold column (its text as
-- wide as the window); `_G.markers(args, pos)` makes the markers of the walkthrough `args` (the
-- tool's arguments) on the file `a.lua`, at position `pos`, through a target of the test's
-- (`_G.redraws` counts its redraw() calls); `_G.virt(lines)` gives the virtual lines of marker
-- lines as `{ row, { "<text>|<hl>", … } }`, the chunks of a line joined by `+` (a chunk's
-- highlight groups joined by `,`).
local PRELUDE = [[
  require("duet").setup({ review = { walkthrough = { sign = ">" } } })
  _G.open = function(old, new, width)
    vim.cmd("silent! %bwipeout!")
    vim.o.columns = 120
    local function side(lines)
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, true, lines)
      return buf
    end
    _G.old_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(_G.old_win, side(old))
    vim.cmd("rightbelow vsplit")
    _G.new_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(_G.new_win, side(new))
    for _, win in ipairs({ _G.old_win, _G.new_win }) do
      vim.api.nvim_win_call(win, function()
        vim.cmd("diffthis")
      end)
      vim.wo[win].foldcolumn = "0"
      vim.wo[win].foldenable = false
      vim.wo[win].signcolumn = "no"
      vim.wo[win].number = false
    end
    vim.api.nvim_win_set_width(_G.new_win, width)
  end
  _G.nth = 900
  _G.markers = function(args, pos)
    local model = require("duet.review.walkthrough.model")
    local walk = assert(model.parse(args))
    local steps = model.steps(walk)
    _G.redraws = 0
    _G.nth = _G.nth + 1
    _G.m = require("duet.review.walkthrough.markers").Markers.new(walk, steps, _G.nth, {
      windows = function()
        return { old = _G.old_win, new = _G.new_win }
      end,
      across = function()
        return nil
      end,
      fit = function()
        return false
      end,
      layer = function()
        return nil
      end,
      at = function(k)
        return { line = steps[k].line, end_line = steps[k].end_line }
      end,
      current = function()
        return pos, "a.lua"
      end,
      redraw = function()
        _G.redraws = _G.redraws + 1
      end,
    })
    return _G.m
  end
  _G.virt = function(lines)
    return vim.tbl_map(function(entry)
      return {
        entry.row,
        vim.tbl_map(function(line)
          return table.concat(
            vim.tbl_map(function(chunk)
              local hl = type(chunk[2]) == "table" and table.concat(chunk[2], ",") or chunk[2]
              return chunk[1] .. "|" .. hl
            end, line),
            "+"
          )
        end, entry.virt),
      }
    end, lines)
  end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE)
    end,
    post_case = function()
      child.stop()
    end,
  },
})

-- A walkthrough of a.lua: group 1 (focus, with a reason and a summary) has a step on line 2 and
-- one on line 4, group 2 a step on line 4 too.
---@param note? string the first step's body (default `One two.`)
---@return table args the walkthrough tool's arguments
local function walk(note)
  note = note or "One two."
  return {
    title = "Tour",
    overview = "The changes.",
    groups = {
      {
        title = "Core",
        attention = "focus",
        reason = "the rename",
        summary = "Renames b.",
        steps = {
          { title = "First", body = note, file = "a.lua", line = 2 },
          { title = "Second", body = "", file = "a.lua", line = 4 },
        },
      },
      { title = "Rest", steps = { { title = "Third", body = "Three.", file = "a.lua", line = 4 } } },
    },
  }
end

local LINES = { "1", "2", "3", "4", "5" }
local LONG = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu"

T["marker_lines"] = MiniTest.new_set({
  parametrize = {
    {
      "the overview: each step's title, a group's name line above its first step's",
      0,
      60,
      "One two.",
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup+ [focus: the rename]|DuetWalkthroughFocus",
            "> step 1.1: First|DuetWalkthroughStep",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStep",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
    {
      "the current step: its attention and reason, its note, the group's summary",
      1,
      60,
      "One two.",
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup+ [focus: the rename]|DuetWalkthroughFocus",
            "  Renames b.|DuetWalkthroughSummary",
            "> step 1.1: First|DuetWalkthroughStepCurrent+ [focus: the rename]|DuetWalkthroughFocus",
            "  One two.|DuetWalkthroughNote",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStep",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
    {
      "a narrow window: the note wrapped, the attention under the title",
      1,
      26,
      LONG,
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup",
            "  [focus: the rename]|DuetWalkthroughFocus",
            "  Renames b.|DuetWalkthroughSummary",
            "> step 1.1: First|DuetWalkthroughStepCurrent",
            "  [focus: the rename]|DuetWalkthroughFocus",
            "  alpha beta gamma delta|DuetWalkthroughNote",
            "  epsilon zeta eta theta|DuetWalkthroughNote",
            "  iota kappa lambda mu|DuetWalkthroughNote",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStep",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
    {
      "the second step current: its group's heading is above the first step, no summary",
      2,
      60,
      "One two.",
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup+ [focus: the rename]|DuetWalkthroughFocus",
            "> step 1.1: First|DuetWalkthroughStep",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStepCurrent+ [focus: the rename]|DuetWalkthroughFocus",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
    {
      "a note with markdown: each span's group over the note's, the markers hidden",
      1,
      60,
      "Calls `parse()` and **checks**.",
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup+ [focus: the rename]|DuetWalkthroughFocus",
            "  Renames b.|DuetWalkthroughSummary",
            "> step 1.1: First|DuetWalkthroughStepCurrent+ [focus: the rename]|DuetWalkthroughFocus",
            "  Calls |DuetWalkthroughNote+parse()|DuetWalkthroughNote,DuetMarkdownCode+ and |DuetWalkthroughNote"
              .. "+checks|DuetWalkthroughNote,DuetMarkdownStrong+.|DuetWalkthroughNote",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStep",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
    {
      "a note that starts with a span: the indent a chunk of its own",
      1,
      60,
      "**Bold** start.",
      {
        {
          1,
          {
            "Group 1/2: Core|DuetWalkthroughGroup+ [focus: the rename]|DuetWalkthroughFocus",
            "  Renames b.|DuetWalkthroughSummary",
            "> step 1.1: First|DuetWalkthroughStepCurrent+ [focus: the rename]|DuetWalkthroughFocus",
            "  |DuetWalkthroughNote+Bold|DuetWalkthroughNote,DuetMarkdownStrong+ start.|DuetWalkthroughNote",
          },
        },
        {
          3,
          {
            "> step 1.2: Second|DuetWalkthroughStep",
            "Group 2/2: Rest|DuetWalkthroughGroup",
            "> step 2.1: Third|DuetWalkthroughStep",
          },
        },
      },
    },
  },
})

T["marker_lines"]["of the steps on the file shown"] = function(_, pos, width, note, want)
  child.lua("_G.open(...)", { LINES, LINES, width })
  child.lua("_G.markers(...)", { walk(note), pos })
  eq(child.lua("return _G.virt(_G.m:marker_lines({ old = _G.old_win, new = _G.new_win }))"), want)
end

T["draw"] = MiniTest.new_set()

T["draw"]["one mark per line in the new window, its sign; clear() removes them"] = function()
  child.lua("_G.open(...)", { LINES, LINES, 60 })
  child.lua("_G.markers(...)", { walk(), 1 })
  local drawn = child.lua([[
    local lines = _G.m:draw()
    local buf = vim.api.nvim_win_get_buf(_G.new_win)
    local marks = vim.api.nvim_buf_get_extmarks(buf, _G.m.ns, 0, -1, { details = true })
    return {
      steps = vim.tbl_map(function(l) return l.steps end, lines),
      marks = vim.tbl_map(function(m) return { m[2], vim.trim(m[4].sign_text), #m[4].virt_lines } end, marks),
      wrapped = _G.m.wrapped,
    }
  ]])
  eq(drawn, { steps = { { 1 }, { 2, 3 } }, marks = { { 1, ">", 4 }, { 3, ">", 3 } }, wrapped = true })
  eq(child.lua("return _G.m:stale(vim.api.nvim_win_get_buf(_G.new_win))"), false)
  child.lua("_G.m:clear()")
  eq(child.lua("return #vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(_G.new_win), _G.m.ns, 0, -1, {})"), 0)
end

T["draw"]["a narrower window: rewrap() asks the owner to draw again, once something is wrapped"] = function()
  child.lua("_G.open(...)", { LINES, LINES, 60 })
  child.lua("_G.markers(...)", { walk(), 1 })
  child.lua("_G.m:draw()")
  child.lua("_G.m:rewrap()")
  eq(child.lua("return _G.redraws"), 0)
  child.lua("vim.api.nvim_win_set_width(_G.new_win, 40)")
  child.lua("_G.m:rewrap()")
  eq(child.lua("return _G.redraws"), 1)
end

T["top"] = MiniTest.new_set()

-- The rows each window shows above its first line, and the blank lines of the markers' own
-- there (top_ns), by side.
local TOP = [[
  local out = {}
  for side, win in pairs({ old = _G.old_win, new = _G.new_win }) do
    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local blank = 0
    local buf = vim.api.nvim_win_get_buf(win)
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, _G.m.top_ns, 0, -1, { details = true })) do
      blank = blank + #m[4].virt_lines
    end
    out[side] = { topline = view.topline, topfill = view.topfill, blank = blank }
  end
  return out
]]

T["top"]["a marker above the first line: blank lines in the other window, both scrolled up to them"] = function()
  child.lua("_G.open(...)", { LINES, LINES, 60 })
  local args = walk()
  args.groups[1].steps[1].line = 1
  child.lua("_G.markers(...)", { args, 1 })
  child.lua("_G.m:draw()")
  -- The heading (its name line, the summary), the title and the note: 4 rows above line 1.
  eq(child.lua(TOP), {
    old = { topline = 1, topfill = 4, blank = 4 },
    new = { topline = 1, topfill = 4, blank = 0 },
  })
  eq(child.lua("return { _G.m.top[_G.old_win], _G.m.top[_G.new_win] }"), { 1, 1 })
end

T["top"]["sync: the other window follows a scroll of the current one above the first line"] = function()
  child.lua("_G.open(...)", { LINES, LINES, 60 })
  local args = walk()
  args.groups[1].steps[1].line = 1
  child.lua("_G.markers(...)", { args, 1 })
  child.lua("_G.m:draw()")
  -- The new window (the current one) scrolled to show 2 of the 4 rows (diff mode syncs the old
  -- one to its filler lines only), then WinScrolled's event comes.
  child.lua([[
    vim.api.nvim_set_current_win(_G.new_win)
    vim.api.nvim_win_call(_G.new_win, function()
      vim.fn.winrestview({ topline = 1, topfill = 2 })
    end)
    vim.cmd.redraw()
  ]])
  child.lua("_G.m:on_scrolled({ [tostring(_G.new_win)] = { topline = 0, topfill = -2 } })")
  eq(child.lua(TOP), {
    old = { topline = 1, topfill = 2, blank = 4 },
    new = { topline = 1, topfill = 2, blank = 0 },
  })
end

T["top"]["no marker at the top: no blank lines, nothing synced"] = function()
  child.lua("_G.open(...)", { LINES, LINES, 60 })
  child.lua("_G.markers(...)", { walk(), 1 })
  child.lua("_G.m:draw()")
  eq(child.lua("return _G.m.top"), vim.NIL)
  eq(child.lua(TOP), {
    old = { topline = 1, topfill = 0, blank = 0 },
    new = { topline = 1, topfill = 0, blank = 0 },
  })
end

return T
