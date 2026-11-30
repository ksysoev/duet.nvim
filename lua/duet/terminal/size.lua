---@brief Sizes of the agent terminal's windows: split and float sizes, window configs. Pure.

local M = {}

---Resolve a size option: a number <= 1 is a fraction of `total`, larger numbers are
---absolute. The result is clamped to [1, total].
---@param value number
---@param total integer
---@return integer
function M.resolve_size(value, total)
  local size = value <= 1 and math.floor(value * total) or math.floor(value)
  return math.max(1, math.min(size, total))
end

---Largest size an absolute split may take so the other windows keep `keep` cells, plus
---one for the separator or status line between them and the split. When `total` is too
---small for both, the split and the rest share it evenly. Pure.
---@param total integer editor columns, or lines available for windows
---@param keep? integer `split.min_code_width` or `split.min_code_height` (default 0)
---@return integer
function M.split_cap(total, keep)
  keep = keep or 0
  return math.max(1, total - keep - 1, math.floor((total - 1) / 2))
end

---Size a split should have. A fraction (`value <= 1`) is its share of `total` and is not
---capped. An absolute size is the user's own size `hand` when they resized the split by
---hand, otherwise `value`, capped by `split_cap()`. Pure.
---@param value number `split.width` or `split.height`
---@param total integer editor columns, or lines available for windows
---@param keep? integer `split.min_code_width` or `split.min_code_height` (default 0)
---@param hand? integer the size the user gave the split by hand
---@return integer
function M.split_target(value, total, keep, hand)
  if value <= 1 then
    return M.resolve_size(value, total)
  end
  return math.max(1, math.min(hand or math.floor(value), M.split_cap(total, keep)))
end

---Split `total` cells over windows in proportion to the sizes they had, each at least 1 when
---there is room for that. Floors first, then one more cell each to the largest remainders,
---the leftmost first on a tie. Pure.
---@param sizes integer[] the sizes before, each at least 1
---@param total integer the cells to share now
---@return integer[]
function M.shares(sizes, total)
  local sum = 0
  for _, s in ipairs(sizes) do
    sum = sum + s
  end
  local out, rest, given = {}, {}, 0
  for i, s in ipairs(sizes) do
    local exact = sum > 0 and s * total / sum or 0
    out[i] = math.max(1, math.floor(exact))
    rest[i] = exact - math.floor(exact)
    given = given + out[i]
  end
  local order = {}
  for i = 1, #sizes do
    order[i] = i
  end
  table.sort(order, function(a, b)
    if rest[a] ~= rest[b] then
      return rest[a] > rest[b]
    end
    return a < b
  end)
  -- Too few given: the largest remainders get one more. Too many (the minimum of 1): the
  -- largest windows give one back.
  local k = 1
  while given < total and #order > 0 do
    local i = order[(k - 1) % #order + 1]
    out[i] = out[i] + 1
    given, k = given + 1, k + 1
  end
  while given > total do
    local largest
    for i = 1, #out do
      if out[i] > 1 and (not largest or out[i] > out[largest]) then
        largest = i
      end
    end
    if not largest then
      break
    end
    out[largest] = out[largest] - 1
    given = given - 1
  end
  return out
end

---Cells a border takes on each side. Pure. A list repeats to 8 parts (corners and edges,
---clockwise from the top-left), as in |nvim_open_win()|; an empty edge takes no space.
---@param border? string|(string|string[])[]
---@return integer top
---@return integer right
---@return integer bottom
---@return integer left
function M.border_size(border)
  if border == nil or border == "" or border == "none" then
    return 0, 0, 0, 0
  elseif border == "shadow" then
    return 0, 1, 1, 0
  elseif type(border) == "string" then
    return 1, 1, 1, 1
  end
  local function edge(i)
    local part = border[(i - 1) % #border + 1]
    if type(part) == "table" then
      part = part[1]
    end
    return (part ~= nil and part ~= "") and 1 or 0
  end
  return edge(2), edge(4), edge(6), edge(8)
end

---@class duet.EditorSize
---@field columns integer editor width
---@field lines integer rows available for windows
---@field top? integer rows taken above them (the tabline)
---@field winbar? boolean a new split has a winbar (it copies the current window's 'winbar')

---Window config for a layout. Pure: depends only on its arguments.
---@param layout "float"|"right"|"left"|"bottom"
---@param opts table the `terminal` config
---@param editor duet.EditorSize
---@param title? string float title, shown when the border has a top edge
---@return vim.api.keyset.win_config
function M.win_config(layout, opts, editor, title)
  local columns, lines = editor.columns, editor.lines
  if layout == "float" then
    local border = opts.float.border
    local top, right, bottom, left = M.border_size(border)
    local pad_w, pad_h = left + right, top + bottom
    local width = M.resolve_size(opts.float.width, math.max(1, columns - pad_w))
    local height = M.resolve_size(opts.float.height, math.max(1, lines - pad_h))
    local cfg = {
      relative = "editor",
      style = "minimal",
      border = border,
      width = width,
      height = height,
      row = (editor.top or 0) + math.max(0, math.floor((lines - height - pad_h) / 2)),
      col = math.max(0, math.floor((columns - width - pad_w) / 2)),
    }
    if title and top > 0 then
      cfg.title = title
      cfg.title_pos = "center"
    end
    return cfg
  elseif layout == "bottom" then
    return { split = "below", win = -1, height = M.split_target(opts.split.height, lines, opts.split.min_code_height) }
  end
  return { split = layout, win = -1, width = M.split_target(opts.split.width, columns, opts.split.min_code_width) }
end

---Size of the window a layout opens, for a terminal started without one: the float's size,
---a side split's width by the rows windows have, or a bottom split's height by the editor's
---width. A split's height leaves out its winbar. Pure.
---@param layout "float"|"right"|"left"|"bottom"
---@param opts table the `terminal` config
---@param editor duet.EditorSize
---@return integer width
---@return integer height
function M.layout_size(layout, opts, editor)
  local cfg = M.win_config(layout, opts, editor)
  if layout == "float" then
    return cfg.width, cfg.height
  end
  local bar = editor.winbar and 1 or 0
  if layout == "bottom" then
    return editor.columns, math.max(1, cfg.height - bar)
  end
  return cfg.width, math.max(1, editor.lines - bar)
end

return M
