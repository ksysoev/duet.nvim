---@brief OSC 8 hyperlinks a program prints in a duet terminal: a tracker of their spans
--- and the link at a position. Part of |duet-links|.

local parse = require("duet.links.parse")
local resolve = require("duet.links.resolve")

local M = {}

local osc8_ns = vim.api.nvim_create_namespace("duet.links.osc8")

---@class duet.links.Span an OSC 8 hyperlink the program printed
---@field uri string its target
---@field s_cell integer 0-based screen cell where it starts
---@field e_cell integer screen cell where it ends (exclusive)
---@field text? string its text, once it is in the buffer; the span counts while it stays
---@field line? string the text of its line when the terminal first wrote it, until settled
---@field early? string the text of its line when TermRequest came, until settled

---@class duet.links.Spans
---@field by_id table<integer, duet.links.Span> by extmark id
---@field order integer[] extmark ids, oldest first; may hold ids already dropped
---@field count integer spans in `by_id`
---@field pending table<integer, true> ids of spans whose line the terminal has not written yet

---OSC 8 spans by buffer.
---@type table<integer, duet.links.Spans>
local osc8_spans = {}
local drop_span

-- At most this many OSC 8 spans are kept per terminal: the oldest go first.
local MAX_OSC8_SPANS = 500

---Text of the buffer between two (0-based row, 0-based col) positions on one row.
---@param buf integer
---@param row integer
---@param s integer
---@param e integer end, exclusive
---@return string
local function slice(buf, row, s, e)
  local ok, text = pcall(vim.api.nvim_buf_get_text, buf, row, s, row, e, {})
  return ok and text[1] or ""
end

---The byte offset in `text` of a 0-based screen cell, as a terminal counts them: a wide
---character takes two cells. Past the end of `text`, its length.
---@param text string
---@param cell integer
---@return integer
function M.cell_to_byte(text, cell)
  local byte, cells = 0, 0
  while cells < cell and byte < #text do
    local len = vim.str_utf_end(text, byte + 1) + 1
    cells = cells + vim.fn.strdisplaywidth(text:sub(byte + 1, byte + len))
    byte = byte + len
  end
  return byte
end

---Forget an OSC 8 span and its extmark.
---@param buf integer
---@param id integer
drop_span = function(buf, id)
  local store = osc8_spans[buf]
  if store and store.by_id[id] then
    store.by_id[id] = nil
    store.pending[id] = nil
    store.count = store.count - 1
  end
  pcall(vim.api.nvim_buf_del_extmark, buf, osc8_ns, id)
end

---Record a span under its extmark, dropping the oldest ones past MAX_OSC8_SPANS.
---@param buf integer
---@param id integer
---@param span duet.links.Span
local function add_span(buf, id, span)
  local store = osc8_spans[buf]
  store.by_id[id] = span
  store.count = store.count + 1
  store.order[#store.order + 1] = id
  if #store.order > 2 * MAX_OSC8_SPANS then
    store.order = vim.tbl_filter(function(old)
      return store.by_id[old] ~= nil
    end, store.order)
  end
  while store.count > MAX_OSC8_SPANS do
    drop_span(buf, table.remove(store.order, 1))
  end
end

---Turn a span into a ranged extmark over its text, from `span.line`: the line as the
---terminal first wrote it after the link, before anything could write over it. The extmark
---has stayed on the span's line, wherever trimming the scrollback moved it, and the text's
---byte columns follow from the screen cells.
---@param buf integer
---@param id integer
local function settle_span(buf, id)
  local store = osc8_spans[buf]
  local span = store and store.by_id[id]
  if not span or not span.line or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  ---@cast store -? -- `span` is in it
  local pos = vim.api.nvim_buf_get_extmark_by_id(buf, osc8_ns, id, {})
  if #pos == 0 then
    drop_span(buf, id)
    return
  end
  local row, line = pos[1], span.line
  ---@cast line string -- checked above
  span.line = nil
  local s, e = M.cell_to_byte(line, span.s_cell), M.cell_to_byte(line, span.e_cell)
  -- Blank cells: the frame with the link was replaced before it was shown.
  if e <= s or not line:sub(s + 1, e):find("%S") then
    drop_span(buf, id)
    return
  end
  -- A TUI prints the same link again on every redraw: keep one span per position.
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, osc8_ns, { row, s }, { row, s }, {})) do
    local other = store.by_id[mark[1]]
    if mark[1] ~= id and other and other.text then
      drop_span(buf, mark[1])
    end
  end
  vim.api.nvim_buf_set_extmark(buf, osc8_ns, row, s, { id = id, end_col = e })
  span.text = line:sub(s + 1, e)
end

---The OSC 8 hyperlink at a (1-based row, 1-based byte col) position, as a link.
---@param buf integer
---@param row integer
---@param col integer
---@param cwd string
---@return duet.Link|nil
local function osc8_at(buf, row, col, cwd)
  local marks = vim.api.nvim_buf_get_extmarks(
    buf,
    osc8_ns,
    { row - 1, 0 },
    { row - 1, -1 },
    { details = true, overlap = true }
  )
  local store = osc8_spans[buf]
  if not store then
    return nil
  end
  for _, mark in ipairs(marks) do
    local id, r, s, details = mark[1], mark[2], mark[3], mark[4]
    ---@cast details -? -- asked for with `details = true`
    local span = store.by_id[id]
    local e = details.end_col
    local inside = span and span.text and e and s < col and col <= e
    ---@cast e integer -- read below only when `inside`, which needs it
    -- Output rewritten over the span makes it stale: its text must still be there.
    if inside and slice(buf, r, s, e) ~= span.text then
      drop_span(buf, id)
      inside = false
    end
    if inside then
      local ref = parse.parse_ref(span.uri, true)
      if ref then
        local abs = resolve.resolve(ref.path, cwd)
        if abs then
          return {
            path = ref.path,
            line = ref.line,
            end_line = ref.end_line,
            col = ref.col,
            s = s + 1,
            e = e,
            row = row,
            abs = abs,
          }
        end
      end
    end
  end
  return nil
end

-- OSC 8 ----------------------------------------------------------------------

---How long to wait, in ms, for the terminal to write a link's line after TermRequest.
---Neovim writes terminal output to the buffer on a 10 ms timer, usually after TermRequest;
---with longer output, sometimes before it, and then no write follows. Read when a link
---comes; only tests change it, to make the line's first write the only source of its text.
M.write_wait_ms = 30

---Take the text of the lines the terminal just wrote for the spans waiting for it. This is
---the first write after the link, so the text is the link's: a later one may have written
---over it. Runs in on_lines, where the buffer can only be read; the rest is scheduled.
---@param buf integer
---@param first integer first line written (0-based)
---@param last integer line after the last one written
local function capture_lines(buf, first, last)
  local store = osc8_spans[buf]
  if not store or next(store.pending) == nil then
    return
  end
  for id in pairs(store.pending) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, osc8_ns, id, {})
    local row = pos[1]
    if row and row >= first and row < last then
      store.pending[id] = nil
      store.by_id[id].early = nil
      store.by_id[id].line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
      vim.schedule(function()
        settle_span(buf, id)
      end)
    end
  end
end

---Record OSC 8 hyperlinks the program in terminal `buf` prints, so the link under the
---cursor can use their target. TermRequest gives screen cells on a row whose text is not
---in the buffer yet, so an extmark marks the row at once (it moves with the line when the
---scrollback is trimmed), and the text and its byte columns are taken when the terminal
---next writes that line. A span remembers its text; once the program writes over it, the
---span no longer counts. A buffer already attached is left as it is, with its spans.
---@param buf integer
function M.attach_osc8(buf)
  if osc8_spans[buf] then
    return
  end
  local open
  local group = vim.api.nvim_create_augroup("duet.links.osc8." .. buf, { clear = true })
  osc8_spans[buf] = { by_id = {}, order = {}, count = 0, pending = {} }
  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, _, last_new)
      if not osc8_spans[buf] then
        return true -- detach
      end
      capture_lines(buf, first, last_new)
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = buf,
    desc = "duet: forget OSC 8 hyperlinks",
    callback = function()
      osc8_spans[buf] = nil
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  vim.api.nvim_create_autocmd("TermRequest", {
    group = group,
    buffer = buf,
    desc = "duet: record OSC 8 hyperlinks",
    callback = function(ev)
      local data = ev.data
      local seq = type(data) == "table" and data.sequence or nil
      local uri = type(seq) == "string" and seq:match("^\27%]8;[^;]*;(.*)$")
      if not uri then
        return
      end
      local cursor = data.cursor
      if uri ~= "" then
        open = cursor and { uri = uri, row = cursor[1], col = cursor[2] } or nil
        return
      end
      local start = open
      open = nil
      if not (start and cursor and start.row >= 1 and cursor[1] == start.row and cursor[2] > start.col) then
        return
      end
      local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, osc8_ns, start.row - 1, 0, {})
      if not ok then
        return
      end
      local span = { uri = start.uri, s_cell = start.col, e_cell = cursor[2] }
      add_span(buf, id, span)
      -- The text is taken from the next write of the line (capture_lines). The line as it
      -- is now may still hold the previous frame of a TUI such as Claude Code, so it only
      -- counts when no write comes: Neovim wrote the line before delivering TermRequest.
      -- Blank cells then drop the span (settle_span).
      span.early = vim.api.nvim_buf_get_lines(buf, start.row - 1, start.row, false)[1] or ""
      osc8_spans[buf].pending[id] = true
      vim.defer_fn(function()
        local store = osc8_spans[buf]
        if store and store.pending[id] then
          store.pending[id] = nil
          span.line, span.early = span.early, nil
          settle_span(buf, id)
        end
      end, M.write_wait_ms)
    end,
  })
end

---The OSC 8 hyperlink at a (1-based row, 1-based byte col) position in `buf`, as a link
---resolved from `cwd`, for duet.links.at() (see osc8_at()).
---@type fun(buf: integer, row: integer, col: integer, cwd: string): duet.Link|nil
M.link_at = osc8_at

return M
