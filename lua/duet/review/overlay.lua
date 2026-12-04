---@brief A key overlay on buffers that are not the overlay's own, e.g. the file's own buffer a
--- review shows on its new side: while a holder holds a buffer, the overlay's keys are mapped
--- on it; on a key, the owner picks the holder whose key it is now (e.g. the review of the
--- current tab), else the key is what it was: the buffer's own mapping, saved when the first
--- holder took the buffer, else the global one, else the key itself. Once the last holder lets
--- go, the overlay's mappings are deleted and the buffer's own ones put back. Nothing here is
--- review-specific: the owner gives the keys, `pick` and `run`.

local M = {}

---A key of an overlay. The owner's own fields (e.g. `run`) are passed back to `pick` and `run`.
---@class duet.review.OverlayKey
---@field mode string
---@field lhs string may start with <LocalLeader>, resolved when a buffer is first held
---@field desc string
---@field [any] any

---@class duet.review.OverlayOpts
---@field keys duet.review.OverlayKey[]|fun(): duet.review.OverlayKey[] the keys, or a function that gives
---them, called each time a buffer is first held (e.g. keys read from the config)
---@field pick fun(holders: table<any, true>, key: duet.review.OverlayKey): any|nil the holder whose
---key it is now, nil: the key is what it was
---@field run fun(holder: any, key: duet.review.OverlayKey)
---@field desc_suffix? string after each key's desc, e.g. ", in the review's tab"

---A key as the overlay mapped it on a buffer.
---@class duet.review.OverlayMapped
---@field mode string
---@field lhs string the key, its leader as it was when mapped
---@field desc string its mapping's description, which tells it is still the overlay's

---A buffer the overlay holds: its holders, the buffer's own mappings of the keys (by mode and
---lhs), put back once none holds it, and the keys as mapped.
---@class duet.review.OverlayBuf
---@field holders table<any, true>
---@field saved table<string, table>
---@field keys duet.review.OverlayMapped[]

---@class duet.review.Overlay
---@field private opts duet.review.OverlayOpts
---@field private bufs table<integer, duet.review.OverlayBuf> by buffer
local Overlay = {}
Overlay.__index = Overlay
M.Overlay = Overlay

---@param opts duet.review.OverlayOpts
---@return duet.review.Overlay
function Overlay.new(opts)
  return setmetatable({ opts = opts, bufs = {} }, Overlay)
end

---Run the mapping `map` of `lhs` (a maparg() dict), or the key itself without one. The keys
---fed get the count typed before `lhs`, as a mapping's keys do.
---@param lhs string
---@param map? table
local function run_mapping(lhs, map)
  local count = vim.v.count > 0 and tostring(vim.v.count) or ""
  if not map then
    vim.api.nvim_feedkeys(count .. vim.keycode(lhs), "ni", false)
    return
  end
  local keys
  if map.callback then
    keys = map.callback()
    if map.expr ~= 1 then
      return
    end
  elseif map.expr == 1 then
    keys = vim.api.nvim_eval(map.rhs)
  else
    keys = map.rhs
  end
  if type(keys) ~= "string" or keys == "" then
    return
  end
  if map.expr ~= 1 or map.replace_keycodes == 1 then
    keys = vim.keycode(keys)
  end
  vim.api.nvim_feedkeys(count .. keys, map.noremap == 1 and "ni" or "mi", false)
end

---The global mapping of `lhs` in `mode`, if any.
---@param mode string
---@param lhs string
---@return table|nil
local function global_mapping(mode, lhs)
  local raw = vim.keycode(lhs)
  for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
    if (map.lhsraw or vim.keycode(map.lhs)) == raw then
      return map
    end
  end
  return nil
end

---Delete the overlay's mappings of `keys` on `buf` and put back the buffer's own mappings of
---them from `saved` (by mode and lhs). A key mapped on the buffer again since (e.g. an LSP
---client's `<LocalLeader>r` set on attach) is no longer the overlay's: it stays as it is.
---@param buf integer
---@param keys duet.review.OverlayMapped[]
---@param saved table<string, table>
local function unmap(buf, keys, saved)
  vim.api.nvim_buf_call(buf, function()
    for _, key in ipairs(keys) do
      local current = vim.fn.maparg(key.lhs, key.mode, false, true)
      -- The overlay's own mapping still: its description.
      local own = current.buffer == 1 and current.desc == key.desc
      if own then
        pcall(vim.keymap.del, key.mode, key.lhs, { buffer = buf })
      end
      local map = own and saved[key.mode .. key.lhs]
      if map then
        local ok, err = pcall(vim.fn.mapset, key.mode, false, map)
        if not ok then
          require("duet.log").warn("review: cannot put back the mapping of %s: %s", map.lhs, err)
        end
      end
    end
  end)
end

---Map the overlay's keys on `buf`, which the holders in `holders` hold: when `pick` gives one
---of them, the key runs for it (e.g. `<Tab>` moves through its review's files); otherwise it
---is what it was: the buffer's own mapping, saved here, else the global one, else the key
---itself. All or nothing: when a key cannot be mapped, the keys mapped before it are deleted,
---the buffer's own mappings of them put back, and the error raised.
---@private
---@param buf integer
---@param holders table<any, true>
---@return table<string, table> saved the buffer's own mappings of the keys, by mode and lhs
---@return duet.review.OverlayMapped[] mapped the keys as mapped, <LocalLeader> as it was then
function Overlay:map(buf, holders)
  local opts = self.opts
  -- <LocalLeader> as it is now: the keys are deleted by what they were mapped as, even when
  -- 'maplocalleader' changes meanwhile.
  local leader = vim.fn.keytrans(vim.keycode("<LocalLeader>"))
  local keys = {}
  local list = opts.keys
  if type(list) == "function" then
    list = list()
  end
  for _, key in ipairs(list) do
    keys[#keys + 1] =
      { mode = key.mode, lhs = (key.lhs:gsub("^<LocalLeader>", function()
        return leader
      end)), key = key }
  end
  local saved = {}
  vim.api.nvim_buf_call(buf, function()
    for _, k in ipairs(keys) do
      local map = vim.fn.maparg(k.lhs, k.mode, false, true)
      if map.buffer == 1 then
        saved[k.mode .. k.lhs] = map
      end
    end
  end)
  local mapped = {}
  for _, k in ipairs(keys) do
    local desc = "duet: " .. k.key.desc .. (opts.desc_suffix or "")
    local ok, err = pcall(vim.keymap.set, k.mode, k.lhs, function()
      local holder = opts.pick(holders, k.key)
      if holder ~= nil then
        return opts.run(holder, k.key)
      end
      run_mapping(k.lhs, saved[k.mode .. k.lhs] or global_mapping(k.mode, k.lhs))
    end, { buffer = buf, desc = desc })
    if not ok then
      -- All or nothing: the keys set so far go, and the buffer's own mappings of them come
      -- back, before the error goes on to the caller.
      unmap(buf, mapped, saved)
      error(err, 0)
    end
    mapped[#mapped + 1] = { mode = k.mode, lhs = k.lhs, desc = desc }
  end
  return saved, mapped
end

---Whether `holder` holds `buf`.
---@param buf integer
---@param holder any
---@return boolean
function Overlay:holds(buf, holder)
  local entry = self.bufs[buf]
  return entry ~= nil and entry.holders[holder] == true
end

---Hold `buf` for `holder`: the first holder maps the keys on it, saving the buffer's own
---mappings of them. A key that cannot be mapped raises its error with the buffer as it was:
---none of the keys mapped, and `buf` not held.
---@param buf integer
---@param holder any
function Overlay:hold(buf, holder)
  local entry = self.bufs[buf]
  if not entry then
    entry = { holders = {}, saved = {}, keys = {} }
    entry.saved, entry.keys = self:map(buf, entry.holders)
    self.bufs[buf] = entry
  end
  entry.holders[holder] = true
end

---`holder` no longer holds `buf`: once no holder does, the keys are what they were.
---@param buf integer
---@param holder any
function Overlay:release(buf, holder)
  local entry = self.bufs[buf]
  if not entry or not entry.holders[holder] then
    return
  end
  entry.holders[holder] = nil
  if next(entry.holders) then
    return
  end
  self.bufs[buf] = nil
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  unmap(buf, entry.keys, entry.saved)
end

---Let go of every buffer `holder` holds.
---@param holder any
function Overlay:release_all(holder)
  local held = {}
  for buf, entry in pairs(self.bufs) do
    if entry.holders[holder] then
      held[#held + 1] = buf
    end
  end
  for _, buf in ipairs(held) do
    self:release(buf, holder)
  end
end

return M
