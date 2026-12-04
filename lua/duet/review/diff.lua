---@brief Line diffs for the review view (pure): the hunks between two versions of a file, and
--- which side and line of the review a line of either window is. The hunks come from
--- |vim.diff()| with the options 'diffopt' gives Neovim's internal diff, so they match what
--- diff mode highlights with it; with an external diff ('diffopt' without `internal`, or
--- 'diffexpr' set) diff mode may highlight other changes.
---
--- Sides (revdiff's): `"+"` a line added or changed, in new-file numbering; `"-"` a line
--- removed or changed, in old-file numbering; `" "` a context line, in new-file numbering.

local M = {}

---A hunk as |vim.diff()| gives it with `result_type = "indices"`: `{ old_start, old_count,
---new_start, new_count }`. A start with a count of 0 is the line after which the other side's
---lines go (0: before the first line).
---@alias duet.review.Hunk integer[]

---The |vim.diff()| options for 'diffopt' (default: the current one): its `algorithm:`,
---`indent-heuristic`, `iwhite`, `iwhiteall`, `iwhiteeol`, `iblank` and `linematch:` items (with
---`linematch`, the hunks pair the lines of a change as diff mode does), and `icase` as `icase =
---true`, which is not a |vim.diff()| option: hunks() compares the lines lowercased.
---@param diffopt? string
---@return table opts
function M.options(diffopt)
  local opts = {}
  for _, item in ipairs(vim.split(diffopt or vim.o.diffopt, ",", { plain = true, trimempty = true })) do
    local algorithm = item:match("^algorithm:(%a+)$")
    if algorithm then
      opts.algorithm = algorithm
    elseif item == "indent-heuristic" then
      opts.indent_heuristic = true
    elseif item == "iwhite" then
      opts.ignore_whitespace_change = true
    elseif item == "iwhiteall" then
      opts.ignore_whitespace = true
    elseif item == "iwhiteeol" then
      opts.ignore_whitespace_change_at_eol = true
    elseif item == "iblank" then
      opts.ignore_blank_lines = true
    elseif item:match("^linematch:%d+$") then
      opts.linematch = tonumber(item:match("%d+"))
    elseif item == "icase" then
      opts.icase = true
    end
  end
  return opts
end

---@param lines string[]
---@return string
local function text(lines)
  if #lines == 0 then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

---A line lowercased with tolower(), which folds more than string.lower(). A NUL can't
---go to a Vimscript function: the text around it is lowered piece by piece.
---@param line string
---@return string
local function lower_line(line)
  if not line:find("\0", 1, true) then
    return vim.fn.tolower(line)
  end
  local pieces = vim.split(line, "\0", { plain = true })
  for i, piece in ipairs(pieces) do
    pieces[i] = vim.fn.tolower(piece)
  end
  return table.concat(pieces, "\0")
end

---@param lines string[]
---@return string[]
local function lower(lines)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = lower_line(line)
  end
  return out
end

---The hunks between `old` and `new`.
---@param old string[]
---@param new string[]
---@param opts? table the options of |vim.diff()| (default: options())
---@return duet.review.Hunk[]
function M.hunks(old, new, opts)
  if #old == 0 and #new == 0 then
    return {}
  end
  local diff_opts = vim.tbl_extend("force", opts or M.options(), { result_type = "indices" })
  local old_text, new_text = text(old), text(new)
  if diff_opts.icase then
    -- vim.diff() has no option for it.
    old_text, new_text = text(lower(old)), text(lower(new))
  end
  diff_opts.icase = nil
  -- vim.text.diff from Neovim 0.12, vim.diff before.
  ---@diagnostic disable-next-line: deprecated -- the fallback for Neovim 0.11
  local diff = (vim.text and vim.text.diff) or vim.diff
  return diff(old_text, new_text, diff_opts) --[[@as duet.review.Hunk[] ]]
end

---The last line of a hunk's range on one side, or the line its other side's lines go after
---when the range is empty.
---@param start integer
---@param count integer
---@return integer
local function last_line(start, count)
  return count > 0 and start + count - 1 or start
end

---Where line `line` of a window is in the review: in the `"new"` window, `"+"` inside a hunk
---and `" "` outside; in the `"old"` window, `"-"` inside a hunk and `" "` outside, with the
---line in new-file numbering. Nil past the `count` lines of the window's side, e.g. on the
---one empty line a window shows for the old side of an added file.
---@param hunks duet.review.Hunk[]
---@param window "old"|"new"
---@param line integer
---@param count integer the number of lines of the window's side (0: none)
---@return { side: duet.Side, line: integer }|nil
function M.locate(hunks, window, line, count)
  if line < 1 or line > count then
    return nil
  end
  if window == "new" then
    for _, hunk in ipairs(hunks) do
      if hunk[4] > 0 and line >= hunk[3] and line < hunk[3] + hunk[4] then
        return { side = "+", line = line }
      end
    end
    return { side = " ", line = line }
  end
  local offset = 0
  for _, hunk in ipairs(hunks) do
    if hunk[2] > 0 and line >= hunk[1] and line < hunk[1] + hunk[2] then
      return { side = "-", line = line }
    end
    if last_line(hunk[1], hunk[2]) < line then
      offset = offset + hunk[4] - hunk[2]
    end
  end
  return { side = " ", line = line + offset }
end

---The last line of the change `line` of `side` is in: for `"+"` the run of added or changed
---lines in new-file numbering, for `"-"` the run of removed or changed lines in old-file
---numbering, across hunks that touch. Nil when `line` is not in a change of `side` (a context
---line `" "` is in none).
---@param hunks duet.review.Hunk[]
---@param side duet.Side
---@param line integer
---@return integer|nil
function M.hunk_end(hunks, side, line)
  if side == " " then
    return nil
  end
  -- The range of a hunk on the side: old for "-", new for "+".
  local s, c = 3, 4
  if side == "-" then
    s, c = 1, 2
  end
  local last
  for _, hunk in ipairs(hunks) do
    local start, count = hunk[s], hunk[c]
    if count > 0 then
      local holds = not last and line >= start and line < start + count
      local touches = last ~= nil and start == last + 1
      if holds or touches then
        last = start + count - 1
      elseif last then
        break
      end
    end
  end
  return last
end

---The gap of the other window in line with gap `gap` of `window`, as diff mode shows them. A
---gap is the place below a line (0: above the first one), where the virtual lines below that
---line and above the next are drawn, before the diff's filler lines. Inside a change, the gap
---below the line the other side pairs with the line; where the other side has filler lines
---instead, the gap below its last line of the change, the one its filler lines are in.
---@param hunks duet.review.Hunk[]
---@param window "old"|"new"
---@param gap integer
---@return integer
function M.across(hunks, window, gap)
  -- The range of a hunk on the window's side, and on the other.
  local s, c, os, oc = 1, 2, 3, 4
  if window == "new" then
    s, c, os, oc = 3, 4, 1, 2
  end
  local offset = 0
  for _, hunk in ipairs(hunks) do
    local start, count = hunk[s], hunk[c]
    if count > 0 and gap >= start and gap < start + count then
      local i = gap - start
      if i < hunk[oc] then
        return hunk[os] + i
      end
      return last_line(hunk[os], hunk[oc])
    end
    if last_line(start, count) < gap then
      offset = offset + hunk[oc] - count
    end
  end
  return gap + offset
end

---The window and line where a place of the review is shown: `"-"` in the old window, `"+"`
---and `" "` in the new one, at the same line.
---@param side duet.Side
---@param line integer
---@return "old"|"new" window
---@return integer line
function M.position(side, line)
  return side == "-" and "old" or "new", line
end

return M
