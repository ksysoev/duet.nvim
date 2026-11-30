---@brief Line diffs for the review view (pure): the hunks between two versions of a file, and
--- which side and line of the review a line of either window is. The hunks come from
--- |vim.diff()| with the options 'diffopt' gives diff mode, so they match what diff mode
--- highlights.
---
--- Sides (revdiff's): `"+"` a line added or changed, in new-file numbering; `"-"` a line
--- removed or changed, in old-file numbering; `" "` a context line, in new-file numbering.

local M = {}

---A hunk as |vim.diff()| gives it with `result_type = "indices"`: `{ old_start, old_count,
---new_start, new_count }`. A start with a count of 0 is the line after which the other side's
---lines go (0: before the first line).
---@alias duet.review.Hunk integer[]

---The |vim.diff()| options for 'diffopt' (default: the current one): its `algorithm:`,
---`indent-heuristic`, `iwhite`, `iwhiteall`, `iwhiteeol` and `iblank` items, and `icase` as
---`icase = true`, which is not a |vim.diff()| option: hunks() compares the lines lowercased.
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

---The hunks between `old` and `new`.
---@param old string[]
---@param new string[]
---@param opts? table |vim.diff()| options (default: options())
---@return duet.review.Hunk[]
function M.hunks(old, new, opts)
  if #old == 0 and #new == 0 then
    return {}
  end
  local diff_opts = vim.tbl_extend("force", opts or M.options(), { result_type = "indices" })
  local old_text, new_text = text(old), text(new)
  if diff_opts.icase then
    -- vim.diff() has no option for it; tolower() folds more than string.lower().
    old_text, new_text = vim.fn.tolower(old_text), vim.fn.tolower(new_text)
  end
  diff_opts.icase = nil
  -- vim.text.diff from Neovim 0.12, vim.diff before.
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
---line in new-file numbering.
---@param hunks duet.review.Hunk[]
---@param window "old"|"new"
---@param line integer
---@return { side: duet.Side, line: integer }
function M.locate(hunks, window, line)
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
