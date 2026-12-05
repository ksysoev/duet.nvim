---@brief Pads for the virtual lines drawn on one side of a review's diff. Neovim lines up
--- the two windows of a diff by their lines and the diff's filler lines only: virtual lines
--- on one side (an annotation's text) push the lines below them down on that side alone. A
--- Pad draws as many blank virtual lines at the place of the other window in line with them
--- (the renderer's across()), so the sides stay in line below them.
---
--- Where the two sides' gaps are paired (across() round-trips: the other window's gap maps
--- back to this one), the other side's own lines at its gap count: a pad draws only what they
--- lack, so both sides show as many rows as the taller. Where across() does not round-trip (a
--- line past the other side's count inside a change with filler lines), a pad is as tall as
--- the lines it matches.
---
--- Each owner of virtual lines in the diff (the annotator, the walkthrough's step markers)
--- has a Pad of its own and draws it again after its own lines: the pads of two owners add up
--- at a place.

local M = {}

---The gap of the other window in line with gap `gap` of `win` (gap g: below line g), or nil
---for none. The renderer's across() (|duet.Renderer|).
---@alias duet.review.Across fun(win: integer, gap: integer): { win: integer, gap: integer }|nil

---@class duet.review.Pad
---@field ns integer the namespace of its blank lines, its own
---@field private across duet.review.Across
---@field private bufs table<integer, true> the buffers its lines are in
local Pad = {}
Pad.__index = Pad
M.Pad = Pad

-- Makes each pad's namespace unique.
local count = 0

---A pad that places its lines with `across`.
---@param across duet.review.Across
---@return duet.review.Pad
function Pad.new(across)
  count = count + 1
  return setmetatable({
    ns = vim.api.nvim_create_namespace("duet.review.pad." .. count),
    across = across,
    bufs = {},
  }, Pad)
end

---The heights of the virtual lines of namespace `ns` in `win`'s buffer, by gap (gap g: below
---line g, where lines above line g + 1 are drawn too).
---@param win integer
---@param ns integer
---@return table<integer, integer>
local function gap_heights(win, ns)
  local heights = {}
  local buf = vim.api.nvim_win_get_buf(win)
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    -- Always there: asked for with `details`.
    local row, details = m[2], m[4] or {}
    local height = details.virt_lines and #details.virt_lines or 0
    if height > 0 and not details.invalid then
      local gap = details.virt_lines_above and row or row + 1
      heights[gap] = (heights[gap] or 0) + height
    end
  end
  return heights
end

---Remove the blank lines drawn.
function Pad:clear()
  for buf in pairs(self.bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
    end
  end
  self.bufs = {}
end

---Pad, in the other window, the virtual lines of namespace `ns` in each of `wins` (the
---diff's windows), in place of the blank lines drawn before. The blank lines show in `wins`
---only (where Neovim has |nvim__ns_set()|): not in another window of the file's own buffer.
---@param ns integer
---@param wins integer[]
function Pad:draw(ns, wins)
  self:clear()
  local shown = {}
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) then
      shown[#shown + 1] = win
    end
  end
  if vim.api.nvim__ns_set then
    local ok, err = pcall(vim.api.nvim__ns_set, self.ns, { wins = shown })
    if not ok then
      require("duet.log").debug("review: pads in every window: %s", err)
    end
  end
  local heights = {}
  for _, win in ipairs(shown) do
    heights[win] = gap_heights(win, ns)
  end
  for _, win in ipairs(shown) do
    for gap, height in pairs(heights[win]) do
      local at = self.across(win, gap)
      local other = at and vim.api.nvim_win_is_valid(at.win) and vim.api.nvim_win_get_buf(at.win)
      -- A gap of the other window's lines (one of another renderer may not be).
      if at and other and at.gap >= 1 and at.gap <= vim.api.nvim_buf_line_count(other) then
        -- Paired gaps: the other side's own lines there count, so both show the taller.
        local back = self.across(at.win, at.gap)
        if back and back.win == win and back.gap == gap then
          height = height - ((heights[at.win] or {})[at.gap] or 0)
        end
        if height > 0 then
          local blank = {}
          for i = 1, height do
            blank[i] = { { "" } }
          end
          vim.api.nvim_buf_set_extmark(other, self.ns, at.gap - 1, 0, { virt_lines = blank })
          self.bufs[other] = true
        end
      end
    end
  end
end

return M
