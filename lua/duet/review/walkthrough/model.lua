---@brief The model of a walkthrough (|duet-tools-walkthrough|): the agent's ordered tour of its
--- changes, an overview and groups of steps, each step on a range of a file of the diff or text
--- only. Pure: parse() checks the shape of the tool's arguments, check() the steps against the
--- diff's files, and outline() and description() give what the review view shows (the panel's
--- entries and the description). The controller is duet.review.walkthrough.

local M = {}

---@alias duet.walkthrough.Attention "focus"|"skim"

---@class duet.walkthrough.Walkthrough
---@field title string
---@field overview string may be ""
---@field groups duet.walkthrough.Group[]

---@class duet.walkthrough.Group
---@field title string
---@field attention? duet.walkthrough.Attention
---@field summary? string
---@field steps duet.walkthrough.Step[]

---@class duet.walkthrough.Step
---@field title string
---@field body string may be ""
---@field attention? duet.walkthrough.Attention
---@field file? string a path of the diff (repo-relative once the tool has resolved it); nil: a text step
---@field side "+"|"-" the side of the diff `line` is on: "+" the new file, "-" the old one
---@field line? integer the first line of the range, in the side's numbering (needs `file`)
---@field end_line? integer the last line of the range (needs `line`; default `line`)
---@field group integer the group's position, 1-based
---@field index integer the step's position in its group, 1-based

---What an entry of the outline is, for the controller: the overview, a group or a step.
---@class duet.walkthrough.EntryKind
---@field kind "overview"|"group"|"step"
---@field step? integer the step's position in steps() (kind "step")
---@field group? integer the group's position (kinds "group" and "step")

-- The sides a step may name, and the diff's side of each.
local SIDES = { new = "+", old = "-" }

---A value as given, with JSON null (vim.NIL) as missing.
---@param value any
---@return any
local function arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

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
---@class duet.walkthrough.Problems
---@field list string[]
local Problems = {}
Problems.__index = Problems

---@param where string "" for the walkthrough itself
---@param msg string
function Problems:add(where, msg)
  self.list[#self.list + 1] = where == "" and msg or (where .. ": " .. msg)
end

---A non-blank string field of `t`, on one line, or a problem.
---@param problems duet.walkthrough.Problems
---@param where string
---@param t table
---@param name string
---@return string|nil
local function title_of(problems, where, t, name)
  local value = arg(t[name])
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
---@param problems duet.walkthrough.Problems
---@param where string
---@param t table
---@param name string
---@param required boolean
---@return string|nil
local function text_of(problems, where, t, name, required)
  local value = arg(t[name])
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
---@param problems duet.walkthrough.Problems
---@param where string
---@param t table
---@return duet.walkthrough.Attention|nil
local function attention_of(problems, where, t)
  local value = arg(t.attention)
  if value == nil then
    return nil
  end
  if value ~= "focus" and value ~= "skim" then
    problems:add(where, 'attention must be "focus" or "skim"')
    return nil
  end
  return value
end

---The step `t`, at `where`.
---@param problems duet.walkthrough.Problems
---@param where string
---@param t any
---@param group integer
---@param index integer
---@return duet.walkthrough.Step|nil
local function parse_step(problems, where, t, group, index)
  if not is_object(t) then
    problems:add(where, "must be an object")
    return nil
  end
  local step = {
    title = title_of(problems, where, t, "title") or "",
    body = text_of(problems, where, t, "body", true) or "",
    attention = attention_of(problems, where, t),
    side = "+",
    group = group,
    index = index,
  }
  local file, side, line, end_line = arg(t.file), arg(t.side), arg(t.line), arg(t.end_line)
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
---@param problems duet.walkthrough.Problems
---@param t any
---@param i integer
---@return duet.walkthrough.Group|nil
local function parse_group(problems, t, i)
  local where = ("group %d"):format(i)
  if not is_object(t) then
    problems:add(where, "must be an object")
    return nil
  end
  local group = {
    title = title_of(problems, where, t, "title") or "",
    attention = attention_of(problems, where, t),
    summary = text_of(problems, where, t, "summary", false),
    steps = {},
  }
  if group.summary and vim.trim(group.summary) == "" then
    group.summary = nil
  end
  local steps = arg(t.steps)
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

---The walkthrough of the tool's arguments `args`, checked for its shape only (see check() for
---the diff): every problem is collected, each naming where it is (`group 2 step 1: missing
---title`), and given in one error.
---@param args any the tool's arguments (a table; nil or vim.NIL: none)
---@return duet.walkthrough.Walkthrough|nil walk
---@return string|nil err "walkthrough: <problem>; <problem>…"
function M.parse(args)
  args = arg(args) or {}
  local problems = setmetatable({ list = {} }, Problems)
  if not is_object(args) then
    return nil, "walkthrough: the arguments must be an object"
  end
  local walk = {
    title = title_of(problems, "", args, "title") or "",
    overview = text_of(problems, "", args, "overview", true) or "",
    groups = {},
  }
  local groups = arg(args.groups)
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
    return nil, "walkthrough: " .. table.concat(problems.list, "; ")
  end
  return walk
end

---The steps of `walk`, in the order given, across its groups.
---@param walk duet.walkthrough.Walkthrough
---@return duet.walkthrough.Step[]
function M.steps(walk)
  local out = {}
  for _, group in ipairs(walk.groups) do
    vim.list_extend(out, group.steps)
  end
  return out
end

---The paths the steps of `walk` name, each once, in the order given.
---@param walk duet.walkthrough.Walkthrough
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
---@param step duet.walkthrough.Step
---@return string
local function where_of(step)
  return ("group %d step %d"):format(step.group, step.index)
end

---The range of a step, for messages: "a.lua:4", "a.lua:4-9", "a.lua:4 (old side)".
---@param step duet.walkthrough.Step
---@return string
local function range_of(step)
  local range = tostring(step.line)
  if step.end_line and step.end_line ~= step.line then
    range = range .. "-" .. step.end_line
  end
  return ("%s:%s%s"):format(step.file, range, step.side == "-" and " (old side)" or "")
end

---The problems of the steps of `walk` against the diff: a file not in it, a range past the end
---of its side. `files` has the line counts of each side of the files of the diff the steps name
---(a path it lacks is not in the diff); a side not read counts as long enough.
---@param walk duet.walkthrough.Walkthrough
---@param files table<string, { old?: integer, new?: integer }>
---@return string[] problems each naming its step, e.g. "group 1 step 2: lua/x.lua is not in the diff"
function M.check(walk, files)
  local problems = {}
  for _, step in ipairs(M.steps(walk)) do
    if step.file then
      local counts = files[step.file]
      if not counts then
        problems[#problems + 1] = ("%s: %s is not in the diff"):format(where_of(step), step.file)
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

---The suffix of an attention, and its highlight group.
---@param attention? duet.walkthrough.Attention
---@return string suffix "" without one
---@return string|nil group
local function attention_suffix(attention)
  if attention == "focus" then
    return " [focus]", "DuetWalkthroughFocus"
  elseif attention == "skim" then
    return " [skim]", "DuetWalkthroughSkim"
  end
  return "", nil
end

---The panel's outline of `walk`: the overview, then each group and its steps, in the order
---given (never sorted). A step targets its file at its line; the overview, a group and a text
---step target no file. `kinds` says what each entry is, by the entry's index.
---@param walk duet.walkthrough.Walkthrough
---@param reviewed table<integer, true> the steps marked reviewed, by their position in steps()
---@return duet.review.OutlineEntry[] entries
---@return duet.walkthrough.EntryKind[] kinds
function M.outline(walk, reviewed)
  local entries = { { label = "Overview", highlights = { { 0, #"Overview", "DuetWalkthroughGroup" } } } }
  local kinds = { { kind = "overview" } } ---@type duet.walkthrough.EntryKind[]
  local flat = 0
  for i, group in ipairs(walk.groups) do
    local head = ("%d. %s"):format(i, group.title)
    local suffix, hl = attention_suffix(group.attention)
    local highlights = { { 0, #head, "DuetWalkthroughGroup" } }
    if hl then
      highlights[#highlights + 1] = { #head + 1, #head + #suffix, hl }
    end
    entries[#entries + 1] = { label = head .. suffix, highlights = highlights }
    kinds[#kinds + 1] = { kind = "group", group = i }
    for j, step in ipairs(group.steps) do
      flat = flat + 1
      local label = ("%d.%d %s"):format(i, j, step.title)
      local step_suffix, step_hl = attention_suffix(step.attention)
      local done = reviewed[flat] == true
      entries[#entries + 1] = {
        label = label .. step_suffix,
        indent = 1,
        marks = done and "✓" or nil,
        line_hl = done and "DuetReviewReviewed" or nil,
        highlights = step_hl and { { #label + 1, #label + #step_suffix, step_hl } } or nil,
        file = step.file,
        side = step.file and step.side or nil,
        line = step.file and step.line or nil,
      }
      kinds[#kinds + 1] = { kind = "step", step = flat, group = i }
    end
  end
  return entries, kinds
end

---The entry of the outline of position `pos` (0: the overview, k: the k-th step of steps()).
---@param kinds duet.walkthrough.EntryKind[]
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

---The position an entry of the outline stands for: the overview (0), a step, or a group's first
---step.
---@param walk duet.walkthrough.Walkthrough
---@param kind duet.walkthrough.EntryKind
---@return integer pos
function M.position_of(walk, kind)
  if kind.kind == "step" then
    return assert(kind.step, "walkthrough: a step entry without its step")
  elseif kind.kind == "group" then
    local pos = 0
    for i = 1, assert(kind.group, "walkthrough: a group entry without its group") - 1 do
      pos = pos + #walk.groups[i].steps
    end
    return pos + 1
  end
  return 0
end

---The view's description at position `pos`: the title and the overview (0), else where the step
---is ("Group i/n · Step j/m", j of its group's m), its group's and its own title (with the
---attention: the step's, else its group's), the group's summary and the step's body.
---@param walk duet.walkthrough.Walkthrough
---@param pos integer 0: the overview; k: the k-th step of steps()
---@return string
function M.description(walk, pos)
  if pos == 0 then
    if walk.overview == "" then
      return walk.title
    end
    return walk.title .. "\n\n" .. walk.overview
  end
  local step = assert(M.steps(walk)[pos], "walkthrough: no such step")
  local group = walk.groups[step.group]
  local suffix = attention_suffix(step.attention or group.attention)
  local text = ("Group %d/%d · Step %d/%d\n%s › %s%s"):format(
    step.group,
    #walk.groups,
    step.index,
    #group.steps,
    group.title,
    step.title,
    suffix
  )
  if group.summary then
    text = text .. "\n" .. group.summary
  end
  if step.body ~= "" then
    text = text .. "\n\n" .. step.body
  end
  return text
end

return M
