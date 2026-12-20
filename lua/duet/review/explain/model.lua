---@brief The model of an explanation (|duet-tools-explain|): the agent's ordered tour of its
--- changes, an overview and groups of steps, each step on a range of a file of the diff, on a
--- range of an unchanged file (a context step) or text only. Pure: parse() checks the shape of the
--- tool's arguments, check() the steps against the diff's files, and outline(), description(),
--- page_parts() and note() give what the review view shows (the panel's entries, the description
--- of a step on a whole file, the page of the overview and of a text step, and the note of a step
--- on code, drawn in the diff).
--- heading() gives a group's line above its first step on code; uncovered() the changes no step
--- covers, which add_uncovered() lists as a last group. The controller is duet.review.explain.

local util = require("duet.util")

local M = {}

---@alias duet.explain.Attention "focus"|"skim"

---@class duet.explain.Explanation
---@field title string
---@field overview string may be ""
---@field groups duet.explain.Group[]
---@field uncovered? integer the changes no step covers (add_uncovered()); nil: none

---@class duet.explain.Group
---@field title string
---@field attention? duet.explain.Attention
---@field reason? string why the attention: free text, one line (at most REASON_MAX characters)
---@field summary? string
---@field steps duet.explain.Step[]

---@class duet.explain.Step
---@field title string
---@field body string may be ""
---@field attention? duet.explain.Attention
---@field reason? string as the group's, for this step
---@field file? string a path of the diff, or of an unchanged file (a context step); repo-relative
---once the tool has resolved it; nil: a text step
---@field side "+"|"-" the side of the diff `line` is on: "+" the new file, "-" the old one
---@field line? integer the first line of the range, in the side's numbering (needs `file`)
---@field end_line? integer the last line of the range (needs `line`; default `line`)
---@field group integer the group's position, 1-based
---@field index integer the step's position in its group, 1-based
---@field context? boolean a context step: `file` is not in the diff, its new side is shown
---read-only (set by the tool)

---What an entry of the outline is, for the controller: the overview, a group or a step.
---@class duet.explain.EntryKind
---@field kind "overview"|"group"|"step"
---@field step? integer the step's position in steps() (kind "step")
---@field group? integer the group's position (kinds "group" and "step")

-- The most characters a reason may have: it is shown in a row of the panel.
M.REASON_MAX = 40

-- The sides a step may name, and the diff's side of each.
local SIDES = { new = "+", old = "-" }

---Whether `value` is a non-empty array (a JSON array).
---@param value any
---@return boolean
local function is_array(value)
  return type(value) == "table" and next(value) ~= nil and vim.islist(value)
end

---Whether `value` is an object (a JSON object: a table that is not a non-empty array).
---@param value any
---@return boolean
local function is_object(value)
  return type(value) == "table" and (next(value) == nil or not vim.islist(value))
end

---Whether `value` is an integer of at least 1.
---@param value any
---@return boolean
local function is_line(value)
  return type(value) == "number" and value >= 1 and math.floor(value) == value
end

---The problems of a value: each one prefixed with where it is ("group 1 step 2: …").
---@class duet.explain.Problems
---@field list string[]
local Problems = {}
Problems.__index = Problems

---@param where string "" for the explanation itself
---@param msg string
function Problems:add(where, msg)
  self.list[#self.list + 1] = where == "" and msg or (where .. ": " .. msg)
end

---A non-blank string field of `t`, on one line, or a problem.
---@param problems duet.explain.Problems
---@param where string
---@param t table
---@param name string
---@return string|nil
local function title_of(problems, where, t, name)
  local value = util.arg(t[name])
  if value == nil or (type(value) == "string" and vim.trim(value) == "") then
    problems:add(where, "missing " .. name)
    return nil
  end
  if type(value) ~= "string" then
    problems:add(where, name .. " must be a string")
    return nil
  end
  -- One line: a title is one row of the panel (each line break, and the blanks around it, a space).
  return vim.trim((value:gsub("%s*[\r\n]+%s*", " ")))
end

---A string field of `t` ("" allowed): required, or optional (nil when missing).
---@param problems duet.explain.Problems
---@param where string
---@param t table
---@param name string
---@param required boolean
---@return string|nil
local function text_of(problems, where, t, name, required)
  local value = util.arg(t[name])
  if value == nil then
    if required then
      problems:add(where, "missing " .. name)
    end
    return nil
  end
  if type(value) ~= "string" then
    problems:add(where, name .. " must be a string")
    return nil
  end
  return (value:gsub("\r\n?", "\n"))
end

---The attention field of `t`, nil when missing.
---@param problems duet.explain.Problems
---@param where string
---@param t table
---@return duet.explain.Attention|nil
local function attention_of(problems, where, t)
  local value = util.arg(t.attention)
  if value == nil then
    return nil
  end
  if value ~= "focus" and value ~= "skim" then
    problems:add(where, 'attention must be "focus" or "skim"')
    return nil
  end
  return value
end

---The reason field of `t`, nil when missing: a non-blank string of at most REASON_MAX characters,
---on one line.
---@param problems duet.explain.Problems
---@param where string
---@param t table
---@return string|nil
local function reason_of(problems, where, t)
  local value = util.arg(t.reason)
  if value == nil then
    return nil
  end
  if type(value) ~= "string" then
    problems:add(where, "reason must be a string")
    return nil
  end
  -- One line: each run of blanks and line breaks a space.
  local reason = vim.trim((value:gsub("%s+", " ")))
  if reason == "" then
    problems:add(where, "reason must not be blank")
    return nil
  end
  -- Characters, not bytes: each UTF-8 sequence counts once (its continuation bytes do not).
  local chars = #reason - select(2, reason:gsub("[\128-\191]", ""))
  if chars > M.REASON_MAX then
    problems:add(where, ("reason is longer than %d characters"):format(M.REASON_MAX))
    return nil
  end
  return reason
end

---The step `t`, at `where`.
---@param problems duet.explain.Problems
---@param where string
---@param t any
---@param group integer
---@param index integer
---@return duet.explain.Step|nil
local function parse_step(problems, where, t, group, index)
  if not is_object(t) then
    problems:add(where, "must be an object")
    return nil
  end
  local step = {
    title = title_of(problems, where, t, "title") or "",
    body = text_of(problems, where, t, "body", true) or "",
    attention = attention_of(problems, where, t),
    reason = reason_of(problems, where, t),
    side = "+",
    group = group,
    index = index,
  }
  local file, side, line, end_line = util.arg(t.file), util.arg(t.side), util.arg(t.line), util.arg(t.end_line)
  if file ~= nil then
    if type(file) ~= "string" or vim.trim(file) == "" then
      problems:add(where, "file must be a non-empty string")
    else
      -- "./a.lua" is "a.lua".
      step.file = (vim.trim(file):gsub("^%./+", ""))
    end
  end
  if side ~= nil then
    if not SIDES[side] then
      problems:add(where, 'side must be "new" or "old"')
    elseif file == nil then
      problems:add(where, "side needs file")
    else
      step.side = SIDES[side]
    end
  end
  if line ~= nil then
    if not is_line(line) then
      problems:add(where, "line must be an integer of at least 1")
    elseif file == nil then
      problems:add(where, "line needs file")
    else
      step.line = line
    end
  end
  if end_line ~= nil then
    if not is_line(end_line) then
      problems:add(where, "end_line must be an integer of at least 1")
    elseif line == nil then
      problems:add(where, "end_line needs line")
    elseif is_line(line) and end_line < line then
      problems:add(where, ("end_line %d is before line %d"):format(end_line, line))
    elseif step.line then
      step.end_line = end_line
    end
  end
  return step
end

---The group `t`, at position `i`.
---@param problems duet.explain.Problems
---@param t any
---@param i integer
---@return duet.explain.Group|nil
local function parse_group(problems, t, i)
  local where = ("group %d"):format(i)
  if not is_object(t) then
    problems:add(where, "must be an object")
    return nil
  end
  local group = {
    title = title_of(problems, where, t, "title") or "",
    attention = attention_of(problems, where, t),
    reason = reason_of(problems, where, t),
    summary = text_of(problems, where, t, "summary", false),
    steps = {},
  }
  if group.summary and vim.trim(group.summary) == "" then
    group.summary = nil
  end
  local steps = util.arg(t.steps)
  if steps == nil or (type(steps) == "table" and next(steps) == nil) then
    problems:add(where, "no steps")
  elseif not is_array(steps) then
    problems:add(where, "steps must be an array")
  else
    for j, s in ipairs(steps) do
      group.steps[#group.steps + 1] = parse_step(problems, ("%s step %d"):format(where, j), s, i, j)
    end
  end
  return group
end

---The explanation of the tool's arguments `args`, checked for its shape only (see check() for
---the diff): every problem is collected, each naming where it is (`group 2 step 1: missing
---title`), and given in one error.
---@param args any the tool's arguments (a table; nil or vim.NIL: none)
---@return duet.explain.Explanation|nil walk
---@return string|nil err "explain: <problem>; <problem>…"
function M.parse(args)
  args = util.arg(args) or {}
  local problems = setmetatable({ list = {} }, Problems)
  if not is_object(args) then
    return nil, "explain: the arguments must be an object"
  end
  local walk = {
    title = title_of(problems, "", args, "title") or "",
    overview = text_of(problems, "", args, "overview", true) or "",
    groups = {},
  }
  local groups = util.arg(args.groups)
  if groups == nil or (type(groups) == "table" and next(groups) == nil) then
    problems:add("", "no groups")
  elseif not is_array(groups) then
    problems:add("", "groups must be an array")
  else
    for i, g in ipairs(groups) do
      walk.groups[#walk.groups + 1] = parse_group(problems, g, i)
    end
  end
  if #problems.list > 0 then
    return nil, "explain: " .. table.concat(problems.list, "; ")
  end
  return walk
end

---The steps of `walk`, in the order given, across its groups.
---@param walk duet.explain.Explanation
---@return duet.explain.Step[]
function M.steps(walk)
  local out = {}
  for _, group in ipairs(walk.groups) do
    vim.list_extend(out, group.steps)
  end
  return out
end

---The paths the steps of `walk` name, each once, in the order given.
---@param walk duet.explain.Explanation
---@return string[]
function M.files(walk)
  local out, seen = {}, {}
  for _, step in ipairs(M.steps(walk)) do
    if step.file and not seen[step.file] then
      seen[step.file] = true
      out[#out + 1] = step.file
    end
  end
  return out
end

---Where a step is, for messages: "group 1 step 2".
---@param step duet.explain.Step
---@return string
local function where_of(step)
  return ("group %d step %d"):format(step.group, step.index)
end

---The range of a step, for messages: "a.lua:4", "a.lua:4-9", "a.lua:4 (old side)".
---@param step duet.explain.Step
---@return string
local function range_of(step)
  local range = tostring(step.line)
  if step.end_line and step.end_line ~= step.line then
    range = range .. "-" .. step.end_line
  end
  return ("%s:%s%s"):format(step.file, range, step.side == "-" and " (old side)" or "")
end

---What check() knows of a file a step names: the line count of each side read; for a context
---file (not in the diff), `context`, and `missing` when the reviewed version has no such file
---(`error`: why it could not be read); `outside` for a path outside the repository, `git` for one
---in its .git directory.
---@class duet.explain.FileCounts
---@field old? integer
---@field new? integer
---@field context? true
---@field missing? true
---@field error? string
---@field outside? true
---@field git? true

---The problems of the steps of `walk` against the diff: a file in neither the diff nor the
---reviewed version (a context file; with why it could not be read), outside the repository or in
---its .git directory, the old side of a context file, a range past the end of its side. `files` has the line counts of each side of the files the
---steps name (a path it lacks is not in the diff); a side not read counts as long enough.
---@param walk duet.explain.Explanation
---@param files table<string, duet.explain.FileCounts>
---@return string[] problems each naming its step, e.g. "group 1 step 2: lua/x.lua is not in the diff"
function M.check(walk, files)
  local problems = {}
  for _, step in ipairs(M.steps(walk)) do
    if step.file then
      local counts = files[step.file]
      if not counts then
        problems[#problems + 1] = ("%s: %s is not in the diff"):format(where_of(step), step.file)
      elseif counts.outside then
        problems[#problems + 1] = ("%s: %s is not in the repository"):format(where_of(step), step.file)
      elseif counts.git then
        problems[#problems + 1] = ("%s: %s is in the repository's .git directory"):format(where_of(step), step.file)
      elseif counts.context and counts.missing then
        problems[#problems + 1] = ("%s: %s is in neither the diff nor the reviewed version%s"):format(
          where_of(step),
          step.file,
          counts.error and (" (%s)"):format(counts.error) or ""
        )
      elseif counts.context and step.side == "-" then
        problems[#problems + 1] = ("%s: %s is not in the diff: a context step shows its new side only"):format(
          where_of(step),
          step.file
        )
      elseif step.line then
        local count = step.side == "-" and counts.old or counts.new
        local last = step.end_line or step.line
        if count and last > count then
          problems[#problems + 1] = ("%s: %s is past the end (%d line%s)"):format(
            where_of(step),
            range_of(step),
            count,
            count == 1 and "" or "s"
          )
        end
      end
    end
  end
  return problems
end

-- The line of a context step's description.
M.CONTEXT_NOTE = "Not in the diff, shown for context."

-- The title of the group duet adds for the changes no step covers.
M.UNCOVERED_TITLE = "Not covered by the explanation"

---A file of the diff for uncovered(): its path and its hunks (diff.hunks(); none for a binary
---file, a submodule or a file renamed without changes).
---@class duet.explain.DiffFile
---@field path string
---@field hunks duet.review.Hunk[]

---Whether the ranges `a1..a2` and `b1..b2` share a line.
---@param a1 integer
---@param a2 integer
---@param b1 integer
---@param b2 integer
---@return boolean
local function overlaps(a1, a2, b1, b2)
  return a1 <= b2 and b1 <= a2
end

---Whether a step's range covers `hunk`: they overlap on the step's side (a hunk with no lines on
---that side, e.g. removed lines for a step on the new side, is not covered).
---@param step duet.explain.Step
---@param hunk duet.review.Hunk
---@return boolean
local function covers(step, hunk)
  local start, count = hunk[3], hunk[4]
  if step.side == "-" then
    start, count = hunk[1], hunk[2]
  end
  local line = step.line
  if count == 0 or not line then
    return false
  end
  return overlaps(line, step.end_line or line, start, start + count - 1)
end

---The changes of the diff no step of `walk` covers, as text-less steps for the group "Not
---covered by the explanation", in the order of `files` (the review's): one per hunk no step's
---range overlaps on the same side, on the hunk's new side (its old side for removed lines only),
---titled by its range ("a.lua:4-9", "a.lua:4 (old side)"); and one per file without hunks that
---no step names (a binary file), on no line. A step on a file without a line covers all of it;
---a context step covers nothing.
---@param walk duet.explain.Explanation
---@param files duet.explain.DiffFile[]
---@return duet.explain.Step[]
function M.uncovered(walk, files)
  -- The steps of each file; true: one covers the whole file.
  local by_file = {} ---@type table<string, duet.explain.Step[]|true>
  for _, step in ipairs(M.steps(walk)) do
    if step.file and not step.context then
      if not step.line then
        by_file[step.file] = true
      elseif by_file[step.file] ~= true then
        local list = by_file[step.file] or {}
        ---@cast list duet.explain.Step[]
        list[#list + 1] = step
        by_file[step.file] = list
      end
    end
  end
  local out = {} ---@type duet.explain.Step[]
  for _, file in ipairs(files) do
    local steps = by_file[file.path]
    if steps ~= true then
      if #file.hunks == 0 then
        if not steps then
          out[#out + 1] = { title = file.path, body = "", file = file.path, side = "+", group = 0, index = 0 }
        end
      else
        for _, hunk in ipairs(file.hunks) do
          local covered = false
          for _, step in ipairs(steps or {}) do
            if covers(step, hunk) then
              covered = true
              break
            end
          end
          if not covered then
            local side, start, count = "+", hunk[3], hunk[4]
            if count == 0 then
              side, start, count = "-", hunk[1], hunk[2]
            end
            ---@type duet.explain.Step
            local step = { title = "", body = "", file = file.path, side = side, line = start, group = 0, index = 0 }
            if count > 1 then
              step.end_line = start + count - 1
            end
            step.title = range_of(step)
            out[#out + 1] = step
          end
        end
      end
    end
  end
  return out
end

---Add the group "Not covered by the explanation" with `steps` (from uncovered()) as the last
---group of `walk`, and their count (walk.uncovered), which the overview shows; no steps: nothing.
---@param walk duet.explain.Explanation
---@param steps duet.explain.Step[]
function M.add_uncovered(walk, steps)
  if #steps == 0 then
    return
  end
  local group = #walk.groups + 1
  for i, step in ipairs(steps) do
    step.group, step.index = group, i
  end
  walk.groups[group] = { title = M.UNCOVERED_TITLE, steps = steps }
  walk.uncovered = #steps
end

-- The highlight group of each attention's mark.
local ATTENTION_HL = { focus = "DuetExplainFocus", skim = "DuetExplainSkim" }

---The mark of an attention and its reason (` [focus]`, ` [focus: <reason>]`, or ` [<reason>]`
---alone), and its highlight group (the attention's; none for a reason alone).
---@param attention? duet.explain.Attention
---@param reason? string
---@return string suffix "" without either
---@return string|nil group
local function attention_suffix(attention, reason)
  if attention and reason then
    return (" [%s: %s]"):format(attention, reason), ATTENTION_HL[attention]
  elseif attention then
    return (" [%s]"):format(attention), ATTENTION_HL[attention]
  elseif reason then
    return (" [%s]"):format(reason), nil
  end
  return "", nil
end

-- The suffix of a context step's label in the outline.
local CONTEXT_SUFFIX = " [context]"

---The panel's outline of `walk`: the overview, then each group and its steps, in the order
---given (never sorted). A group's and a step's label end with its own attention and reason, if
---any (` [focus: <reason>]`). A step targets its file, with no line: the explanation's on_select
---puts the cursor on the step's line as its edits moved it (#517); the overview, a group and a text
---step target no file. A context step's label ends with ` [context]` (DuetExplainContext).
---A step marked reviewed, and a group whose steps all are, has the reviewed mark
---(duet.review.panel's REVIEWED, DuetReviewReviewed).
---`kinds` says what each entry is, by the entry's index.
---@param walk duet.explain.Explanation
---@param reviewed table<integer, true> the steps marked reviewed, by their position in steps()
---@return duet.review.OutlineEntry[] entries
---@return duet.explain.EntryKind[] kinds
function M.outline(walk, reviewed)
  local reviewed_mark = require("duet.review.panel").REVIEWED
  local entries = { { label = "Overview", highlights = { { 0, #"Overview", "DuetExplainGroup" } } } }
  local kinds = { { kind = "overview" } } ---@type duet.explain.EntryKind[]
  local flat = 0
  for i, group in ipairs(walk.groups) do
    local head = ("%d. %s"):format(i, group.title)
    local suffix, hl = attention_suffix(group.attention, group.reason)
    local highlights = { { 0, #head, "DuetExplainGroup" } }
    if hl then
      highlights[#highlights + 1] = { #head + 1, #head + #suffix, hl }
    end
    local all_done = true
    for k = flat + 1, flat + #group.steps do
      all_done = all_done and reviewed[k] == true
    end
    entries[#entries + 1] = {
      label = head .. suffix,
      highlights = highlights,
      marks = all_done and reviewed_mark or nil,
      line_hl = all_done and "DuetReviewReviewed" or nil,
    }
    kinds[#kinds + 1] = { kind = "group", group = i }
    for j, step in ipairs(group.steps) do
      flat = flat + 1
      local label = ("%d.%d %s"):format(i, j, step.title)
      local step_suffix, step_hl = attention_suffix(step.attention, step.reason)
      local done = reviewed[flat] == true
      local step_highlights = {}
      if step_hl then
        step_highlights[#step_highlights + 1] = { #label + 1, #label + #step_suffix, step_hl }
      end
      label = label .. step_suffix
      if step.context then
        step_highlights[#step_highlights + 1] = { #label + 1, #label + #CONTEXT_SUFFIX, "DuetExplainContext" }
        label = label .. CONTEXT_SUFFIX
      end
      entries[#entries + 1] = {
        label = label,
        indent = 1,
        marks = done and reviewed_mark or nil,
        line_hl = done and "DuetReviewReviewed" or nil,
        highlights = #step_highlights > 0 and step_highlights or nil,
        file = step.file,
        side = step.file and step.side or nil,
      }
      kinds[#kinds + 1] = { kind = "step", step = flat, group = i }
    end
  end
  return entries, kinds
end

---The entry of the outline of position `pos` (0: the overview, k: the k-th step of steps()).
---@param kinds duet.explain.EntryKind[]
---@param pos integer
---@return integer|nil
function M.entry_of(kinds, pos)
  for index, kind in ipairs(kinds) do
    if (pos == 0 and kind.kind == "overview") or (kind.kind == "step" and kind.step == pos) then
      return index
    end
  end
  return nil
end

---The positions in steps() of the first and the last step of group `g` of `walk`.
---@param walk duet.explain.Explanation
---@param g integer the group's position, 1-based
---@return integer first
---@return integer last
function M.group_steps(walk, g)
  local first = 1
  for i = 1, g - 1 do
    first = first + #walk.groups[i].steps
  end
  return first, first + #walk.groups[g].steps - 1
end

---The position an entry of the outline stands for: the overview (0), a step, or a group's first
---step.
---@param walk duet.explain.Explanation
---@param kind duet.explain.EntryKind
---@return integer pos
function M.position_of(walk, kind)
  if kind.kind == "step" then
    return assert(kind.step, "explain: a step entry without its step")
  elseif kind.kind == "group" then
    return (M.group_steps(walk, assert(kind.group, "explain: a group entry without its group")))
  end
  return 0
end

---What an entry of the outline is about, for a question (duet.review.Outline.about), in the agent's
---words as it wrote them (markdown and ```mermaid fences too): the overview's title and text, a group's
---summary, or a step's note, named with its group's title and, for a step on a file, its place.
---@param walk duet.explain.Explanation
---@param kind duet.explain.EntryKind
---@param at? { line?: integer, end_line?: integer } where the step's lines are now (default: as given)
---@return duet.review.Subject
function M.subject(walk, kind, at)
  ---@param text string|nil
  ---@return string[] lines without the blank lines at the end
  local function lines_of(text)
    return vim.split((text or ""):gsub("%s+$", ""), "\n", { plain = true, trimempty = true })
  end
  if kind.kind == "overview" then
    return {
      label = "overview",
      name = "the overview of the explanation",
      lines = lines_of(walk.title .. "\n\n" .. walk.overview),
    }
  end
  local group = walk.groups[kind.group]
  if kind.kind == "group" then
    return {
      label = ("group %d"):format(kind.group),
      name = ('group %d of the explanation, "%s"'):format(kind.group, group.title),
      lines = lines_of(group.summary),
    }
  end
  local step = assert(M.steps(walk)[kind.step], "explain: no such step")
  local where = ""
  if step.file and step.line then
    local now = at and vim.tbl_extend("force", step, { line = at.line, end_line = at.end_line }) or step
    where = (" (%s)"):format(range_of(now))
  elseif step.file then
    where = (" (%s)"):format(step.file)
  end
  local label = ("step %d.%d"):format(step.group, step.index)
  return {
    label = label,
    name = ('%s of the explanation, "%s"%s, in the group "%s"'):format(label, step.title, where, group.title),
    lines = lines_of(step.body),
  }
end

---The attention and reason of step `step` where it is the current one: the step's attention,
---else its group's; the step's reason, else the group's when the step has no other attention than
---its group's.
---@param step duet.explain.Step
---@param group duet.explain.Group
---@return duet.explain.Attention|nil attention
---@return string|nil reason
local function current_attention(step, group)
  local reason = step.reason
  if not reason and (step.attention == nil or step.attention == group.attention) then
    reason = group.reason
  end
  return step.attention or group.attention, reason
end

---The mark of step `step`'s attention and reason where the step is the current one (the
---description of a step with no line, the title line of a step on code): the attention is the step's,
---else its group's. The group's reason goes with the group's attention: a step with an
---attention of its own takes the group's reason only when the two attentions are the same.
---@param step duet.explain.Step
---@param group duet.explain.Group
---@return string suffix "" without either
---@return string|nil hl the attention's highlight group
local function current_suffix(step, group)
  return attention_suffix(current_attention(step, group))
end

---The view's description at position `pos`: the title and the overview (0); for a step on code
---(a file and a line) "": its note is drawn in the diff (note()); for a step with no line (a
---text step, or one on a whole file, which has no marker in the diff) where it is ("Group i/n ·
---Step j/m", j of its group's m; `· context` after it for a context step), its group's and its
---own title (with the attention: the step's, else its group's; and the reason: the step's, else
---its group's when the step has no other attention than its group's), the group's summary, the
---line `Not in the diff, shown for context.` of a context step and the step's body.
---@param walk duet.explain.Explanation
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return string
function M.description(walk, pos)
  local texts = vim.tbl_map(function(part)
    return part.text
  end, M.description_parts(walk, pos))
  return table.concat(texts, "\n")
end

---description()'s text in parts, joined by line breaks: the agent's text (the overview, a group's
---summary, a step's body) with `markdown`, drawn as markdown (each part apart, as the notes and
---summaries in the diff are), and duet's lines around it (the titles, the position, the context
---note and the blank lines between) without: shown as written. {} for a step on code. The
---overview and a text step's body (no file) have `diagrams`: their ```mermaid fences are the
---diagrams their page shows (page_parts()).
---@param walk duet.explain.Explanation
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return duet.markdown.Part[]
function M.description_parts(walk, pos)
  if pos == 0 then
    local head = walk.title
    if walk.uncovered then
      head = ("%s\n%d change%s not covered"):format(head, walk.uncovered, walk.uncovered == 1 and "" or "s")
    end
    local parts = { { text = head, markdown = false } }
    if walk.overview ~= "" then
      parts[#parts + 1] = { text = "", markdown = false }
      parts[#parts + 1] = { text = walk.overview, markdown = true, diagrams = true }
    end
    return parts
  end
  local step = assert(M.steps(walk)[pos], "explain: no such step")
  if step.file and step.line then
    return {}
  end
  local group = walk.groups[step.group]
  local suffix = current_suffix(step, group)
  local parts = {
    {
      text = ("Group %d/%d · Step %d/%d%s\n%s › %s%s"):format(
        step.group,
        #walk.groups,
        step.index,
        #group.steps,
        step.context and " · context" or "",
        group.title,
        step.title,
        suffix
      ),
      markdown = false,
    },
  }
  if group.summary then
    parts[#parts + 1] = { text = group.summary, markdown = true }
  end
  if step.context then
    parts[#parts + 1] = { text = M.CONTEXT_NOTE, markdown = false }
  end
  if step.body ~= "" then
    parts[#parts + 1] = { text = "", markdown = false }
    -- A text step's body carries diagrams; a step on a whole file's shows its fences as written.
    parts[#parts + 1] = { text = step.body, markdown = true, diagrams = step.file == nil or nil }
  end
  return parts
end

---A title on one line: its line breaks as spaces.
---@param title string
---@return string
local function one_line(title)
  return (title:gsub("\r?\n", " "))
end

---The head of the page of text step `step` (markdown): its title as a heading, a blank line, and
---where it is (`Group g/n · Step j/m`, `· context` for a context step, `· <group title>`, and the
---attention and reason: ` · **focus**: <reason>`, ` · **focus**`, or ` · <reason>`), with the line
---`Not in the diff, shown for context.` under it for a context step.
---@param walk duet.explain.Explanation
---@param step duet.explain.Step
---@return string
local function step_head(walk, step)
  local group = walk.groups[step.group]
  local position = ("Group %d/%d · Step %d/%d%s · %s"):format(
    step.group,
    #walk.groups,
    step.index,
    #group.steps,
    step.context and " · context" or "",
    one_line(group.title)
  )
  local attention, reason = current_attention(step, group)
  if attention and reason then
    position = ("%s · **%s**: %s"):format(position, attention, reason)
  elseif attention then
    position = ("%s · **%s**"):format(position, attention)
  elseif reason then
    position = ("%s · %s"):format(position, reason)
  end
  local lines = { "# " .. one_line(step.title), "", position }
  if step.context then
    lines[#lines + 1] = M.CONTEXT_NOTE
  end
  return table.concat(lines, "\n")
end

---The page at position `pos` (duet.review.explain.page) in parts, all markdown but the blank
---lines between them: the overview's when it is not empty (the heading `# Overview`, the
---explanation's title and the count of changes not covered on the lines under it, then the
---overview), a text step's (one without a file: its head, step_head(), then its group's summary and
---its body); nil where there is no page (an empty overview, a step on code or on a whole file),
---whose description is the view's (description_parts()). The overview and a text step's body have
---`diagrams`: their ```mermaid fences are the diagrams the page shows.
---@param walk duet.explain.Explanation
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return duet.markdown.Part[]|nil
function M.page_parts(walk, pos)
  if pos == 0 then
    if not walk.overview:find("%S") then
      return nil
    end
    local head = { "# Overview" } ---@type string[]
    local about = {} ---@type string[]
    local title = one_line(walk.title)
    if title:find("%S") then
      about[#about + 1] = title
    end
    if walk.uncovered then
      about[#about + 1] = ("%d change%s not covered"):format(walk.uncovered, walk.uncovered == 1 and "" or "s")
    end
    if #about > 0 then
      head[#head + 1] = ""
      vim.list_extend(head, about)
    end
    return {
      { text = table.concat(head, "\n"), markdown = true },
      { text = "", markdown = false },
      { text = walk.overview, markdown = true, diagrams = true },
    }
  end
  local step = assert(M.steps(walk)[pos], "explain: no such step")
  if step.file then
    return nil
  end
  local parts = { { text = step_head(walk, step), markdown = true } } ---@type duet.markdown.Part[]
  local group = walk.groups[step.group]
  if group.summary then
    parts[#parts + 1] = { text = "", markdown = false }
    parts[#parts + 1] = { text = group.summary, markdown = true }
  end
  if step.body ~= "" then
    parts[#parts + 1] = { text = "", markdown = false }
    parts[#parts + 1] = { text = step.body, markdown = true, diagrams = true }
  end
  return parts
end

---The note of a step on code while it is the current one, drawn in the diff under its title.
---@class duet.explain.Note
---@field suffix string the attention and reason after the title (` [focus: <reason>]`); "": none
---@field suffix_hl? string the attention's highlight group
---@field lines string[] the note's lines, not wrapped: may be empty

---The note of the step at position `pos`, a step on code: its attention and reason (the step's,
---else its group's, as description() gives a text step's) and its lines: `Not in the diff, shown
---for context.` first for a context step, then the body's, its line breaks kept, without the blank
---lines at its end (an empty body, or one of white space only: none). nil at the overview (0) and for a step with no line (a text step, one on a whole file),
---whose text is the description's.
---@param walk duet.explain.Explanation
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return duet.explain.Note|nil
function M.note(walk, pos)
  local step = pos > 0 and M.steps(walk)[pos] or nil
  if not (step and step.file and step.line) then
    return nil
  end
  local suffix, hl = current_suffix(step, walk.groups[step.group])
  local lines = {} ---@type string[]
  if step.context then
    lines[#lines + 1] = M.CONTEXT_NOTE
  end
  if step.body ~= "" then
    local body = vim.split(step.body, "\n", { plain = true })
    -- A body that ends with line breaks or blank lines has no blank last lines (one of white
    -- space only: no lines).
    while #body > 0 and not body[#body]:find("%S") do
      body[#body] = nil
    end
    vim.list_extend(lines, body)
  end
  return { suffix = suffix, suffix_hl = hl, lines = lines }
end

---The heading of a group in the diff, above the title of its first step on code.
---@class duet.explain.Heading
---@field name string the group's position and title: `Group <i>/<n>: <title>`
---@field suffix string the group's attention and reason (` [focus: <reason>]`); "": none
---@field suffix_hl? string the attention's highlight group
---@field summary string[] the group's summary, not wrapped, while the step is the current one: may be empty

---The heading drawn above step `k`'s title: the step's group's, when `k` is the group's first
---step on code (a file and a line; text steps and steps on a whole file have no marker), else
---nil. The summary's lines (its line breaks kept, without the blank lines at its end) only while
---`k` is the current step (`pos`).
---@param walk duet.explain.Explanation
---@param k integer the step's position in steps()
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return duet.explain.Heading|nil
function M.heading(walk, k, pos)
  local all = M.steps(walk)
  local step = all[k]
  if not (step and step.file and step.line) then
    return nil
  end
  local first = M.group_steps(walk, step.group)
  for j = first, k - 1 do
    if all[j].file and all[j].line then
      return nil
    end
  end
  local group = walk.groups[step.group]
  local suffix, hl = attention_suffix(group.attention, group.reason)
  local summary = {} ---@type string[]
  if k == pos and group.summary then
    summary = vim.split(group.summary, "\n", { plain = true })
    while #summary > 0 and not summary[#summary]:find("%S") do
      summary[#summary] = nil
    end
  end
  return {
    name = ("Group %d/%d: %s"):format(step.group, #walk.groups, group.title),
    suffix = suffix,
    suffix_hl = hl,
    summary = summary,
  }
end

return M
