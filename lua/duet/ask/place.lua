---@brief Where the question popup goes (pure): over the bottom rows of the agent's terminal
--- window, as wide as it, or centred in the editor when the terminal is not shown in the current
--- tab. M.config() gives the nvim_open_win() config of the popup for its content's height.

local M = {}

-- The popup's border: a cell on each side.
local BORDER = 2

-- The widest a centred popup gets, in cells.
local MAX_WIDTH = 80

-- The narrowest a centred popup gets, in cells, when the editor has room.
local MIN_WIDTH = 20

---What the popup is placed over: the terminal window (`win`, `width`, `height`), or the editor
---(`columns`, `lines`: the room for windows, without the command line).
---@class duet.ask.Anchor
---@field win? integer the terminal window: the popup lies over its bottom rows
---@field width? integer the window's width, with `win`
---@field height? integer the window's height, with `win`
---@field columns? integer the editor's columns, without `win`
---@field lines? integer the editor's lines for windows, without `win`

---The inner width of the popup over `anchor` (its border left out).
---@param anchor duet.ask.Anchor
---@return integer
function M.width(anchor)
  if anchor.win then
    return math.max(1, (anchor.width or 1) - BORDER)
  end
  local columns = anchor.columns or 1
  local width = math.min(columns - 4, MAX_WIDTH)
  if width < MIN_WIDTH then
    width = math.min(MIN_WIDTH, columns - BORDER)
  end
  return math.max(1, width)
end

---The nvim_open_win() config of the popup over `anchor`, `content_height` rows of text (at most
---the room it has): relative to the terminal window, over its bottom rows; else centred in the
---editor. A rounded border, the minimal style.
---@param anchor duet.ask.Anchor
---@param content_height integer
---@return vim.api.keyset.win_config
function M.config(anchor, content_height)
  local width = M.width(anchor)
  local config = { border = "rounded", style = "minimal", width = width } ---@type vim.api.keyset.win_config
  if anchor.win then
    local room = anchor.height or 1
    local height = math.max(1, math.min(content_height, room - BORDER))
    config.relative = "win"
    config.win = anchor.win
    config.height = height
    config.row = math.max(0, room - (height + BORDER))
    config.col = 0
    return config
  end
  local columns, lines = anchor.columns or 1, anchor.lines or 1
  local height = math.max(1, math.min(content_height, lines - 4))
  config.relative = "editor"
  config.height = height
  config.row = math.max(0, math.floor((lines - height - BORDER) / 2))
  config.col = math.max(0, math.floor((columns - width - BORDER) / 2))
  return config
end

return M
