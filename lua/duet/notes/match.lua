---@brief Where a note's lines are now in its file (pure): the search that moves a note after its
--- file changed outside its buffer (duet.notes.drift). The note's saved lines are looked for as a
--- whole (every line of a range, exactly):
---
--- 1. at the line they were saved at;
--- 2. else the match nearest to it within WINDOW lines either way (on a tie, the earlier one);
--- 3. else the one match in the whole file, when there is only one;
--- 4. else none: the note is stale.

local M = {}

-- How far from the saved line, either way, the nearest match is looked for.
M.WINDOW = 100

---Whether `want` is in `lines` from line `at`.
---@param lines string[]
---@param want string[]
---@param at integer
---@return boolean
local function matches_at(lines, want, at)
  if at < 1 or at + #want - 1 > #lines then
    return false
  end
  for i, line in ipairs(want) do
    if lines[at + i - 1] ~= line then
      return false
    end
  end
  return true
end

---The line where `want` starts in `lines`, looked for from line `start` (see the module's rule).
---@param lines string[] the file's lines
---@param want string[] the note's saved lines, not empty
---@param start integer the line they were saved at
---@param window? integer how far from `start` the nearest match is looked for (default M.WINDOW)
---@return integer|nil line nil when they are not there, or are more than once and none is near
function M.find(lines, want, start, window)
  if #want == 0 then
    return nil
  end
  if matches_at(lines, want, start) then
    return start
  end
  window = window or M.WINDOW
  for d = 1, window do
    if matches_at(lines, want, start - d) then
      return start - d
    end
    if matches_at(lines, want, start + d) then
      return start + d
    end
  end
  local found
  for at = 1, #lines - #want + 1 do
    if matches_at(lines, want, at) then
      if found then
        return nil
      end
      found = at
    end
  end
  return found
end

return M
