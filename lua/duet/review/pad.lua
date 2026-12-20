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
--- Each owner of virtual lines in the diff (the annotator, the explanation's step markers)
--- has a Pad of its own and draws it again after its own lines: the pads of two owners add up
--- at a place.
--- A pad draws nothing above the first line (gap 0, diff mode's 'topfill'): an owner with lines
--- there draws their blank lines itself (duet.review.explain.markers).
---
--- Where a pad meets the owner's own lines below a line (the shorter of two paired notes),
--- its blank lines go after them in the owner's own mark, through the owner's `fit`: Neovim
--- does not keep two marks at one place in the order they were made (a third mark there, such
--- as a note's anchor, changes it), so a mark of their own could draw above the note. Those
--- blank lines have the highlight `DuetPadBlank`, by which the heights leave them out.
---
--- Another owner's pad (the explanation's, facing a note) puts its blank lines in the note's
--- mark too, through a `fit` of the annotator's (the view's fit()). Each pad's blank lines are
--- tagged as its own (a highlight of its own before `DuetPadBlank`), so a pad's fit or clear
--- replaces or removes only its own lines there: the pads still add up.
---
--- Blocks facing filler lines (#506): a block is the k lines below gap g0 of one side that the
--- other side shows as k filler lines at its gap G (the filler side). Neovim draws every virtual
--- line at a gap before the gap's filler lines, so a blank line drawn at G for a virtual line
--- inside the block (at gap g0 + j, j = 1..k) would sit above the filler, out of line. A pad
--- with a layer (the view's Layer, one per view) leaves those gaps to it, and the layer lays
--- out each block for the virtual lines of all its pads at once: in the filler side, after
--- everything else at G, for each j up to the last with virtual lines, one drawn filler line
--- (DiffDelete, the window's 'fillchars' `diff` character) facing line g0 + j, then a blank line
--- for each virtual line at gap g0 + j; in the other side, after the lines below line g0 + k, a
--- blank line for each drawn filler line, facing the last of diff mode's filler lines. The lines
--- above line g0 + k + 1 (an explanation's marker on the line after the block) stay right above
--- that line, so they face diff mode's filler lines, never a blank line: the row right above the
--- filler side's line in line with it is always a filler line. The layer ends the filler side's
--- lines with a blank line for each of them, so the lines below stay in line; when it draws
--- filler lines too, it draws one for each line of the block, so no line of the block faces
--- those blank lines.
---
--- "After everything else" at a gap is a mark above the line after it at a column past the
--- line's end (below the last line, for the gap below it), and "after the lines below line g" a
--- mark below it at its end: Neovim draws the virtual lines at a gap in the order of their
--- marks' places, those below the line before first, each row by column. On an empty line there
--- is no column past the start, and the order of the marks at one place is Neovim's own:
--- another owner's lines at that place may come after the layer's. A block above the filler side's first line has no layer's lines,
--- as across() gives no gap there: diff mode syncs that window's 'topfill' to its filler lines
--- only, so lines drawn above them would never show.

local M = {}

---The gap of the other window in line with gap `gap` of `win` (gap g: below line g), or nil
---for none. The renderer's across() (duet.Renderer).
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
---@field source? integer the namespace of the virtual lines it pads, while they are drawn with a layer (the layer reads it)
---@field private across duet.review.Across
---@field private fit? duet.review.Fit
---@field private layer? fun(): duet.review.Layer|nil the view's filler layer
---@field private wins integer[] the windows it last drew in
---@field private bufs table<integer, true> the buffers its lines are in
---@field private fitted table<integer, table<integer, true>> the rows, by buffer, of the owner's lines it added blank lines to
local Pad = {}
Pad.__index = Pad
M.Pad = Pad

-- Makes each pad's and layer's namespace unique.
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
---lines below a line go after them; with `layer`, the gaps of the blocks facing filler lines
---are the layer's (see the module's header).
---@param across duet.review.Across
---@param fit? duet.review.Fit
---@param layer? fun(): duet.review.Layer|nil the view's filler layer (nil: none, or none yet)
---@return duet.review.Pad
function Pad.new(across, fit, layer)
  count = count + 1
  local tag = BLANK .. count
  vim.api.nvim_set_hl(0, BLANK, { default = true })
  vim.api.nvim_set_hl(0, tag, { default = true })
  return setmetatable({
    ns = vim.api.nvim_create_namespace("duet.review.pad." .. count),
    tag = tag,
    across = across,
    fit = fit,
    layer = layer,
    wins = {},
    bufs = {},
    fitted = {},
  }, Pad)
end

---The heights of the virtual lines of namespace `ns` in `win`'s buffer, by gap (gap g: below
---line g, where lines above line g + 1 are drawn too): the owner's own lines, or with `all`
---every line drawn (pads' blank lines too); and of those, the lines above line g + 1, by gap.
---@param win integer
---@param ns integer
---@param all? boolean
---@return table<integer, integer> heights
---@return table<integer, integer> above
local function gap_heights(win, ns, all)
  local heights, above = {}, {}
  local buf = vim.api.nvim_win_get_buf(win)
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    -- Always there: asked for with `details`.
    local row, details = m[2], m[4] or {}
    local lines = details.virt_lines
    local height = lines and (all and #lines or #M.own(lines)) or 0
    if height > 0 and not details.invalid then
      local gap = details.virt_lines_above and row or row + 1
      heights[gap] = (heights[gap] or 0) + height
      if details.virt_lines_above then
        above[gap] = (above[gap] or 0) + height
      end
    end
  end
  return heights, above
end

---The valid windows of `wins`, the namespace `ns` drawn in them only (where Neovim has
---|nvim__ns_set()|): not in another window of the file's own buffer.
---@param ns integer
---@param wins integer[]
---@return integer[]
local function scope(ns, wins)
  local shown = {}
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) then
      shown[#shown + 1] = win
    end
  end
  if vim.api.nvim__ns_set then
    local ok, err = pcall(vim.api.nvim__ns_set, ns, { wins = shown })
    if not ok then
      require("duet.log").debug("review: pads in every window: %s", err)
    end
  end
  return shown
end

---A block of lines facing filler lines (see the module's header).
---@class duet.review.Block
---@field win integer the window with the filler lines
---@field gap integer its gap they are in (0: above its first line)
---@field g0 integer the gap of the other window above the block's lines
---@field k integer the filler lines, as many as the block's lines
---@field j integer the place in it of the gap asked for: gap g0 + j of the other window

---The block facing filler lines that gap `gap` of `win` is in, below one of the block's lines
---(gap g0 + j, j = 1..k), or nil. None above the other window's first line, where `across`
---gives no gap (see the module's header).
---@param across duet.review.Across
---@param win integer
---@param gap integer
---@return duet.review.Block|nil
function M.block(across, win, gap)
  -- Without `filler` in 'diffopt' diff mode shows none (diff_filler() still counts them).
  if not vim.tbl_contains(vim.split(vim.o.diffopt, ","), "filler") then
    return nil
  end
  local at = across(win, gap)
  if not (at and vim.api.nvim_win_is_valid(at.win)) then
    return nil
  end
  local back = across(at.win, at.gap)
  if not (back and back.win == win) then
    return nil
  end
  local k = vim.api.nvim_win_call(at.win, function()
    return vim.fn.diff_filler(at.gap + 1)
  end)
  local j = gap - back.gap
  if j < 1 or j > k then
    return nil
  end
  return { win = at.win, gap = at.gap, g0 = back.gap, k = k, j = j }
end

---Remove the blank lines drawn, those after the owner's lines too.
---@private
function Pad:erase()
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

---Remove the blank lines drawn, those after the owner's lines too, and the layer's lines for
---the owner's virtual lines (the layer draws those of its other pads again).
function Pad:clear()
  self:erase()
  local layer = self.source and self.layer and self.layer()
  self.source = nil
  if layer then
    layer:draw(self.wins)
  end
end

---Pad, in the other window, the virtual lines of namespace `ns` in each of `wins` (the
---diff's windows), in place of the blank lines drawn before; then the layer, if any, lays out
---the blocks facing filler lines again. The blank lines show in `wins` only (where Neovim has
---|nvim__ns_set()|): not in another window of the file's own buffer.
---@param ns integer
---@param wins integer[]
function Pad:draw(ns, wins)
  self:erase()
  local shown = scope(self.ns, wins)
  self.wins = shown
  local layer = self.layer and self.layer()
  local heights = {}
  for _, win in ipairs(shown) do
    heights[win] = gap_heights(win, ns)
  end
  for _, win in ipairs(shown) do
    for gap, height in pairs(heights[win]) do
      local at = self.across(win, gap)
      local other = at and vim.api.nvim_win_is_valid(at.win) and vim.api.nvim_win_get_buf(at.win)
      -- A gap of a block facing filler lines is the layer's (see the module's header).
      if layer and M.block(self.across, win, gap) then
        height = 0
      end
      -- A gap of the other window's lines (one of another renderer may not be).
      if at and other and at.gap >= 1 and at.gap <= vim.api.nvim_buf_line_count(other) and height > 0 then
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
  if layer then
    self.source = ns
    layer:add(self)
    layer:draw(shown)
  end
end

---The filler layer of a review's diff (see the module's header): the lines of the blocks facing
---filler lines, laid out for the virtual lines of all its pads. One per view.
---@class duet.review.Layer
---@field ns integer the namespace of its lines, its own
---@field private across duet.review.Across
---@field private pads table<duet.review.Pad, true> weak keys: the pads that drew with it
---@field private bufs table<integer, true> the buffers its lines are in
local Layer = {}
Layer.__index = Layer
M.Layer = Layer

-- A column past the end of any line: a mark there (not strict) is at the end of its line, after
-- the marks at its start.
local END_COL = 2 ^ 30

---A layer that finds the blocks with `across`.
---@param across duet.review.Across
---@return duet.review.Layer
function Layer.new(across)
  count = count + 1
  vim.api.nvim_set_hl(0, BLANK, { default = true })
  return setmetatable({
    ns = vim.api.nvim_create_namespace("duet.review.pad.layer." .. count),
    across = across,
    pads = setmetatable({}, { __mode = "k" }),
    bufs = {},
  }, Layer)
end

---Lay out the virtual lines `pad` pads too, while it has a `source`.
---@param pad duet.review.Pad
function Layer:add(pad)
  self.pads[pad] = true
end

---Remove the lines drawn.
function Layer:clear()
  for buf in pairs(self.bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
    end
  end
  self.bufs = {}
end

---The diff character of 'fillchars' in `win` (default `-`).
---@param win integer
---@return string
local function fill_char(win)
  local value = vim.api.nvim_get_option_value("fillchars", { win = win })
  for item in value:gmatch("[^,]+") do
    local char = item:match("^diff:(.+)$")
    if char then
      return char
    end
  end
  return "-"
end

---Draw `lines` in `buf` after every other virtual line at gap `gap`: above the line after it,
---at that line's end; the gap below the last line, below it, at its end. With `below`, after the
---lines below line `gap` only (before those above the line after it): below it, at its end.
---@param buf integer
---@param ns integer
---@param gap integer
---@param lines table[]
---@param below? boolean
local function draw_after(buf, ns, gap, lines, below)
  local last = vim.api.nvim_buf_line_count(buf)
  local above = gap < last and not below
  vim.api.nvim_buf_set_extmark(buf, ns, above and gap or math.min(gap, last) - 1, END_COL, {
    strict = false,
    virt_lines = lines,
    virt_lines_above = above,
  })
end

---Lay out the blocks facing filler lines in `wins` (the diff's windows) for the virtual lines
---of the pads, in place of the lines drawn before.
---@param wins integer[]
function Layer:draw(wins)
  self:clear()
  local shown = scope(self.ns, wins)
  local sources = {}
  for pad in pairs(self.pads) do
    if pad.source then
      sources[pad.source] = true
    end
  end
  -- By the filler window and gap: the block, the window of its lines, the rows at each j (the
  -- lines above the line after the block left out) and the rows of those lines (`after`).
  local blocks = {}
  for _, win in ipairs(shown) do
    local heights, above = {}, {}
    for ns in pairs(sources) do
      local all, up = gap_heights(win, ns, true)
      for gap, height in pairs(all) do
        heights[gap] = (heights[gap] or 0) + height
        above[gap] = (above[gap] or 0) + (up[gap] or 0)
      end
    end
    for gap, height in pairs(heights) do
      local b = M.block(self.across, win, gap)
      if b then
        local key = b.win .. ":" .. b.gap
        blocks[key] = blocks[key] or { block = b, lines_win = win, rows = {}, after = 0 }
        local entry = blocks[key]
        -- The lines above the line after the block stay right above it (see the module's header).
        local up = b.j == b.k and above[gap] or 0
        entry.after = entry.after + up
        if height > up then
          entry.rows[b.j] = (entry.rows[b.j] or 0) + height - up
        end
      end
    end
  end
  for _, entry in pairs(blocks) do
    local b = entry.block
    local last = 0
    for j in pairs(entry.rows) do
      last = math.max(last, j)
    end
    -- The blank lines of the lines above the line after the block come after the drawn filler
    -- lines: with any drawn, one for each line of the block, so none of them faces those blank
    -- lines.
    if last > 0 and entry.after > 0 then
      last = b.k
    end
    local fill = { { fill_char(b.win):rep(vim.o.columns), "DiffDelete" } }
    local blank = { { "", BLANK } }
    local filler_side, lines_side = {}, {}
    for j = 1, last do
      filler_side[#filler_side + 1] = fill
      for _ = 1, entry.rows[j] or 0 do
        filler_side[#filler_side + 1] = blank
      end
      lines_side[#lines_side + 1] = blank
    end
    for _ = 1, entry.after do
      filler_side[#filler_side + 1] = blank
    end
    if #filler_side > 0 then
      local filler_buf = vim.api.nvim_win_get_buf(b.win)
      draw_after(filler_buf, self.ns, b.gap, filler_side)
      self.bufs[filler_buf] = true
    end
    if #lines_side > 0 then
      local lines_buf = vim.api.nvim_win_get_buf(entry.lines_win)
      draw_after(lines_buf, self.ns, b.g0 + b.k, lines_side, true)
      self.bufs[lines_buf] = true
    end
  end
end

return M
