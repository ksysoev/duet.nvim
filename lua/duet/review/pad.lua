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
---
--- Where a pad meets the owner's own lines below a line (the shorter of two paired notes),
--- its blank lines go after them in the owner's own mark, through the owner's `fit`: Neovim
--- does not keep two marks at one place in the order they were made (a third mark there, such
--- as a note's anchor, changes it), so a mark of their own could draw above the note. Those
--- blank lines have the highlight `DuetPadBlank`, by which the heights leave them out.
---
--- Another owner's pad (the walkthrough's, facing a note) puts its blank lines in the note's
--- mark too, through a `fit` of the annotator's (the view's fit()). Each pad's blank lines are
--- tagged as its own (a highlight of its own before `DuetPadBlank`), so a pad's fit or clear
--- replaces or removes only its own lines there: the pads still add up.

local M = {}

---The gap of the other window in line with gap `gap` of `win` (gap g: below line g), or nil
---for none. The renderer's across() (|duet.Renderer|).
---@alias duet.review.Across fun(win: integer, gap: integer): { win: integer, gap: integer }|nil

---The owner's own lines below row `row` (0-based) of `buf` followed by the blank lines `blank`
---of the pad tagged `tag` (each with the highlight `DuetPadBlank`) in place of those of that
---pad it had, the other pads' kept: true when it has lines there, so the pad draws none of its
---own. Given an empty `blank`, it drops that pad's. The annotator's, for another owner's pad
---(the view's fit()), takes them always: with no text there, in a mark of its own.
---@alias duet.review.Fit fun(buf: integer, row: integer, blank: table[], tag: string): boolean

---@class duet.review.Pad
---@field ns integer the namespace of its blank lines, its own
---@field tag string the highlight its blank lines have before `DuetPadBlank`, its own
---@field private across duet.review.Across
---@field private fit? duet.review.Fit
---@field private bufs table<integer, true> the buffers its lines are in
---@field private fitted table<integer, table<integer, true>> the rows, by buffer, of the owner's lines it added blank lines to
local Pad = {}
Pad.__index = Pad
M.Pad = Pad

-- Makes each pad's namespace unique.
local count = 0

-- The highlight of a pad's blank lines (empty: it shows nothing), by which they are told from
-- the owner's own lines.
local BLANK = "DuetPadBlank"
M.BLANK = BLANK

---Whether `line`, a line of virt_lines, is a pad's blank line.
---@param line table[] its chunks
---@return boolean
local function is_blank(line)
  local hl = line[1] and line[1][2]
  if type(hl) == "table" then
    hl = hl[#hl]
  end
  return #line == 1 and line[1][1] == "" and hl == BLANK
end

---The tag of `line`, a pad's blank line (see Pad.tag), or nil.
---@param line table[] its chunks
---@return string|nil
local function tag_of(line)
  local hl = line[1] and line[1][2]
  if is_blank(line) and type(hl) == "table" and #hl > 1 then
    return hl[1]
  end
  return nil
end

---The lines of `virt_lines` without a pad's blank lines.
---@param virt_lines table[]
---@return table[]
function M.own(virt_lines)
  return vim.tbl_filter(function(line)
    return not is_blank(line)
  end, virt_lines)
end

---The lines of `virt_lines` with the blank lines `blank` of the pad tagged `tag` in place of
---that pad's: the owner's own lines, then the other pads' blank lines, then `blank`.
---@param virt_lines table[]
---@param blank table[]
---@param tag string
---@return table[]
function M.refit(virt_lines, blank, tag)
  local out = M.own(virt_lines)
  for _, line in ipairs(virt_lines) do
    if is_blank(line) and tag_of(line) ~= tag then
      out[#out + 1] = line
    end
  end
  return vim.list_extend(out, blank)
end

---A pad that places its lines with `across`; with `fit`, its blank lines at the owner's own
---lines below a line go after them.
---@param across duet.review.Across
---@param fit? duet.review.Fit
---@return duet.review.Pad
function Pad.new(across, fit)
  count = count + 1
  local tag = BLANK .. count
  vim.api.nvim_set_hl(0, BLANK, { default = true })
  vim.api.nvim_set_hl(0, tag, { default = true })
  return setmetatable({
    ns = vim.api.nvim_create_namespace("duet.review.pad." .. count),
    tag = tag,
    across = across,
    fit = fit,
    bufs = {},
    fitted = {},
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
    local height = details.virt_lines and #M.own(details.virt_lines) or 0
    if height > 0 and not details.invalid then
      local gap = details.virt_lines_above and row or row + 1
      heights[gap] = (heights[gap] or 0) + height
    end
  end
  return heights
end

---Remove the blank lines drawn, those after the owner's lines too.
function Pad:clear()
  for buf, rows in pairs(self.fitted) do
    if vim.api.nvim_buf_is_valid(buf) then
      for row in pairs(rows) do
        self.fit(buf, row, {}, self.tag)
      end
    end
  end
  self.fitted = {}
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
            blank[i] = { { "", { self.tag, BLANK } } }
          end
          local row = at.gap - 1
          if self.fit and self.fit(other, row, blank, self.tag) then
            self.fitted[other] = self.fitted[other] or {}
            self.fitted[other][row] = true
          else
            vim.api.nvim_buf_set_extmark(other, self.ns, row, 0, { virt_lines = blank })
            self.bufs[other] = true
          end
        end
      end
    end
  end
end

return M
