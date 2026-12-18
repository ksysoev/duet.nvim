---@brief The review's keys: the one table of the keys a review maps, read by the view
--- (duet.review.ui: its key maps, the annotation keys, the keys of the file's own buffer and the
--- owner keys it forwards there), the review session (q, Q, O, c), the explanation (r, its key names)
--- and config (the explanation-key check: an explanation key may not be one of these). A key added
--- here is checked with no other change. Every key but the panel's `<CR>` works on the file's own
--- buffer too: a new key sets `own`, as typed where Vim leaves the key free there, else after
--- <LocalLeader>.
--- Data only: requires nothing, so config can read it at setup() without loading the review.

local M = {}

---@class duet.review.KeyDef
---@field name string what the key does, the name its readers look it up by (M.lhs)
---@field lhs string the key, as the review maps it
---@field own? "typed"|"leader" on the file's own buffer: mapped as typed, or after <LocalLeader>
---(there the plain keys are Vim's: they edit the file, search, …); nil: not mapped there
---@field owner? boolean a key of the view's owner (the review session's, the explanation's), which
---the view forwards on the file's own buffer after <LocalLeader> (a view without it leaves it to
---what it was)
---@field visual? boolean an owner's key that works on a Visual selection too
---@field panel? boolean mapped on the file panel only

---The review's keys, in the order the explanation-key check compares them (the clash it names
---first). Diff mode's `]c` and `[c` are Neovim's: config adds them.
---@type duet.review.KeyDef[]
M.list = {
  { name = "submit", lhs = "q", owner = true, own = "leader" },
  { name = "discard", lhs = "Q", owner = true, own = "leader" },
  { name = "flush", lhs = "O", owner = true, own = "leader" },
  -- Only in a review with duet.review.SessionOpts.side_conversation.
  { name = "ask", lhs = "c", owner = true, visual = true, own = "leader" },
  -- The view's "mark the file reviewed", which an explanation's "mark the step reviewed" replaces.
  { name = "mark", lhs = "r", owner = true, own = "leader" },
  { name = "next_file", lhs = "<Tab>", own = "typed" },
  { name = "prev_file", lhs = "<S-Tab>", own = "typed" },
  { name = "next_annotation", lhs = "]a", own = "typed" },
  { name = "prev_annotation", lhs = "[a", own = "typed" },
  { name = "annotate", lhs = "a", own = "leader" },
  { name = "annotate_file", lhs = "A", own = "leader" },
  { name = "edit", lhs = "e", own = "leader" },
  { name = "delete", lhs = "d", own = "leader" },
  { name = "list", lhs = "@", own = "leader" },
  { name = "reload", lhs = "R", own = "leader" },
  { name = "panel", lhs = "f", own = "leader" },
  { name = "filter", lhs = "F", own = "leader" },
  { name = "help", lhs = "?", own = "leader" },
  { name = "open", lhs = "<CR>", panel = true },
}

---Each key's lhs by name (M.list).
---@type table<string, string>
M.lhs = {}
for _, key in ipairs(M.list) do
  M.lhs[key.name] = key.lhs
end

---The panel's mouse keys: a click (its release), and the double to quadruple click (the press)
---with the drag and release that follow it.
M.mouse = {
  click = "<LeftRelease>",
  ---@type { press: string, drag: string, release: string }[]
  multi = {},
}
for count = 2, 4 do
  M.mouse.multi[#M.mouse.multi + 1] = {
    press = ("<%d-LeftMouse>"):format(count),
    drag = ("<%d-LeftDrag>"):format(count),
    release = ("<%d-LeftRelease>"):format(count),
  }
end

---The explanation's step keys (|duet-config-review-explain|), by their config names.
M.explain_steps = { "next_step", "prev_step" }

---The explanation's group keys, added after its step keys.
M.explain_groups = { "next_group", "prev_group", "mark_group" }

---The explanation's diagram key (show, focus or close its page, the float of the overview and a
---text step with their diagrams), added after its group keys.
M.explain_diagram = { "diagram" }

---The explanation's keys by their config names: the step keys, the group keys, then the diagram
---key, in the order they are checked (a clash leaves the later one out).
---@type string[]
M.explain = {}
for _, names in ipairs({ M.explain_steps, M.explain_groups, M.explain_diagram }) do
  for _, name in ipairs(names) do
    M.explain[#M.explain + 1] = name
  end
end

return M
