---@brief Notes drawn in the code windows: one annotator (duet.review.annotate) per project root
--- and buffer, over a target of its own, so a note shows as a review's annotation does (its sign
--- on its lines, its text in virtual lines below) in every code window that shows the file, and
--- follows the edits of the buffer. Not in a float, a review's windows (they show the review's
--- own annotations) nor the window of a document the agent showed.
---
--- The project of a window is the root of its current directory (duet.notes.root()), so two
--- windows of one buffer with other directories may draw other notes. An annotator is made for a
--- buffer that has notes, or that a note is added to, and kept while the buffer is loaded: while
--- no window draws its notes (the buffer hidden, or shown only in a window that cannot draw them:
--- another project's, a diff window) its marks are bare (duet.review.AnnotateTarget `buffer`),
--- still following the edits of the buffer. Each render writes the lines the marks moved to back
--- to the store first, as an edit may have come without TextChanged (an LSP edit of a buffer that
--- is not the current one). It is dropped (its lines written back first) once the buffer is
--- unloaded. start() sets the autocommands up, once: the first `:Duet note`, or the restore of
--- plugin/duet.lua once a file opens while notes are saved. A window opened, closed or shown
--- another buffer draws the notes again in every window, but a float, which draws none.
---
--- toggle_text() hides the notes' text (their virtual lines) and keeps their signs, in every
--- window, also in those that draw notes later; a second call shows it again. It holds for the
--- editor session.
---
--- A file changed outside its buffer moves its notes by their text (duet.notes.drift): an
--- annotator made for a buffer that is not modified checks its notes first, so a buffer loaded
--- draws them where their text is now; so does one read again or reloaded with `:e!`
--- (BufReadPost: its annotator's marks, which the reload left where they were, are dropped
--- without being written back, its notes checked, also when the buffer is still 'modified', and
--- drawn again; an open input stays). A write (BufWritePost) takes their lines as their
--- reference. A stale note is drawn with `notes.stale_sign` and DuetNoteStale. The notes of a new
--- file not written yet (BufNewFile, or a buffer whose file is not on disk when start() runs)
--- are not stale for their file missing (duet.notes.drift.new_file()).

local util = require("duet.util")

local M = {}

---@class duet.notes.Drawn
---@field annotator duet.review.Annotator
---@field root string
---@field buf integer
---@field file string the buffer's file as its notes name it

-- The annotators, by root and buffer (key()).
---@type table<string, duet.notes.Drawn>
local drawn = {}

-- The augroup, once start() ran.
---@type integer|nil
local group

-- A refresh is scheduled for the next turn.
local scheduled = false

-- The notes' text is hidden: their signs only (toggle_text()).
local text_hidden = false

-- The highlight of a stale note's sign and text.
local STALE_HL = "DuetNoteStale"

---@param root string
---@param buf integer
---@return string
local function key(root, buf)
  return root .. "\0" .. buf
end

---Whether notes may be drawn in `win`: a code window (util.is_code_window()) that does not float,
---is not a review's nor in diff mode (their virtual lines would break the alignment of the diff)
---and shows a buffer with a file.
---@param win integer
---@return boolean
function M.accepts(win)
  if not vim.api.nvim_win_is_valid(win) or util.is_float(win) or not util.is_code_window(win) then
    return false
  end
  if vim.wo[win].diff then
    return false
  end
  -- Before the review loads there is no review window.
  local ui = package.loaded["duet.review.ui"]
  if ui and ui.is_review_window(win) then
    return false
  end
  return util.file_path(vim.api.nvim_win_get_buf(win)) ~= nil
end

---The windows that draw the notes of `root` in `buf`.
---@param root string
---@param buf integer
---@return integer[]
local function windows_of(root, buf)
  local out = {}
  if not vim.api.nvim_buf_is_valid(buf) then
    return out
  end
  local notes = require("duet.notes")
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if M.accepts(win) and notes.root(win) == root then
      out[#out + 1] = win
    end
  end
  return out
end

---The target of the notes of `root` in `buf`, whose file they name `file`: the windows that draw
---them, one line side (" "), the current window when it is one of them, and `buf` to keep the
---marks in while no window draws them. A stale note has a sign of its own; one added or whose
---text is saved is current, its lines its reference (duet.notes.drift.make_current()).
---@param root string
---@param buf integer
---@param file string
---@param store duet.Store
---@return duet.review.AnnotateTarget
local function target(root, buf, file, store)
  local function drawn_wins()
    return windows_of(root, buf)
  end
  ---The current window when it draws them.
  ---@return integer|nil
  local function current()
    local win = vim.api.nvim_get_current_win()
    return vim.tbl_contains(drawn_wins(), win) and win or nil
  end
  ---@type duet.review.AnnotateTarget
  return {
    file = function()
      return file
    end,
    files = function()
      return { file }
    end,
    drawn = drawn_wins,
    buffer = function()
      return buf
    end,
    windows = function()
      return { new = current() or drawn_wins()[1] }
    end,
    location = function(row)
      if not current() then
        return nil
      end
      return { side = " ", line = row or vim.api.nvim_win_get_cursor(0)[1] }
    end,
    show = function(_, _, line, done)
      local win = vim.api.nvim_get_current_win()
      if line and vim.api.nvim_win_get_buf(win) == buf then
        pcall(vim.api.nvim_win_set_cursor, win, { line, 0 })
      end
      if done then
        done()
      end
    end,
    words = { context = "notes", noun = "note" },
    show_text = function()
      return not text_hidden
    end,
    mark = function(a)
      if not a.stale then
        return nil
      end
      vim.api.nvim_set_hl(0, STALE_HL, { link = "DiagnosticWarn", default = true })
      return { sign = require("duet.config").get().notes.stale_sign, hl = STALE_HL }
    end,
    saved = function(id)
      require("duet.notes.drift").make_current(store, id, buf)
    end,
  }
end

---Make the annotator of the notes of `root` in `buf`. A buffer that is not modified holds its
---file as it is on disk: its notes are checked first (duet.notes.drift.check()), so they are
---drawn where their text is.
---@param root string
---@param buf integer
---@param file string
---@param store duet.Store
---@return duet.notes.Drawn
local function make(root, buf, file, store)
  if vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified then
    local drift = require("duet.notes.drift")
    drift.warn(drift.check(store, file, buf))
  end
  local entry = {
    annotator = require("duet.review.annotate").Annotator.new(store, target(root, buf, file, store)),
    root = root,
    buf = buf,
    file = file,
  }
  drawn[key(root, buf)] = entry
  return entry
end

---Drop the annotator `k`, its lines written back to the store first.
---@param k string
local function drop(k)
  local entry = drawn[k]
  drawn[k] = nil
  if not entry then
    return
  end
  local ok, err = pcall(entry.annotator.sync_all, entry.annotator)
  if not ok then
    require("duet.log").warn("notes: cannot write the lines of %s back: %s", entry.file, err)
  end
  entry.annotator:detach()
end

---Draw `entry` in the windows that draw it now, bare in none: the lines its marks moved to are
---written back to the store first (an edit may have come without TextChanged).
---@param entry duet.notes.Drawn
local function show(entry)
  local ok, err = pcall(entry.annotator.sync_all, entry.annotator)
  if not ok then
    require("duet.log").warn("notes: cannot write the lines of %s back: %s", entry.file, err)
  end
  entry.annotator:render()
end

---Draw the notes again in every window that may draw them (accepts()): an annotator for each
---buffer whose project has notes on its file. One no window draws is kept bare while its buffer
---is loaded (BufUnload drops it).
function M.refresh()
  local notes = require("duet.notes")
  local live = {} ---@type table<string, { root: string, buf: integer }>
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if M.accepts(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      local root = notes.root(win)
      live[key(root, buf)] = { root = root, buf = buf }
    end
  end
  for k, entry in pairs(drawn) do
    if not vim.api.nvim_buf_is_loaded(entry.buf) then
      drop(k)
    elseif not live[k] then
      show(entry)
    end
  end
  for k, at in pairs(live) do
    local entry = drawn[k]
    if not entry then
      local file = notes.file_of(at.buf, at.root)
      local store, err = notes.store(at.root)
      if not store then
        require("duet.log").warn("%s", err)
      elseif file and #store:list(file) > 0 then
        entry = make(at.root, at.buf, file, store)
      end
    end
    if entry then
      show(entry)
    end
  end
end

---refresh() on the next turn, once however many events ask for it in this one.
local function schedule_refresh()
  if scheduled then
    return
  end
  scheduled = true
  vim.schedule(function()
    scheduled = false
    M.refresh()
  end)
end

-- The events of one window: of the current one, but WinClosed, whose match names its window.
local WINDOW_EVENTS = { BufWinEnter = true, WinNew = true, WinClosed = true }

---The floating window `ev` is an event of, which draws no note (accepts()), so nothing drawn
---changes with it: a float opened (WinNew and BufWinEnter run in it, also when it does not take
---the focus), shown another buffer, or closed (WinClosed runs while it is still valid).
---@param ev vim.api.keyset.create_autocmd.callback_args
---@return integer|nil win nil for the event of a window that does not float, or of no one window
local function float_of(ev)
  if not WINDOW_EVENTS[ev.event] then
    return nil
  end
  local win = ev.event == "WinClosed" and tonumber(ev.match) or vim.api.nvim_get_current_win()
  if win and vim.api.nvim_win_is_valid(win) and util.is_float(win) then
    return win
  end
  return nil
end

---A window event: refresh() on the next turn, but for a float's. A float opened may be made a
---split in the same turn, with no event of its own (nvim_win_set_config()), so the next turn
---looks at it again.
---@param ev vim.api.keyset.create_autocmd.callback_args
local function on_window_event(ev)
  local float = float_of(ev)
  if not float then
    schedule_refresh()
  elseif ev.event ~= "WinClosed" then
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(float) and not util.is_float(float) then
        schedule_refresh()
      end
    end)
  end
end

---The annotators of `buf`.
---@param buf integer
---@return duet.notes.Drawn[]
local function of_buf(buf)
  local out = {}
  for _, entry in pairs(drawn) do
    if entry.buf == buf then
      out[#out + 1] = entry
    end
  end
  return out
end

---Set the autocommands up, once, and draw the notes on the next turn.
function M.start()
  if group then
    return
  end
  group = vim.api.nvim_create_augroup("duet.notes", { clear = true })
  -- The new files opened before: a buffer whose file is not on disk.
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local path = vim.api.nvim_buf_is_loaded(buf) and util.file_path(buf)
    if path and not vim.uv.fs_stat(path) then
      require("duet.notes.drift").new_file(buf, true)
    end
  end
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew", "WinClosed", "TabEnter", "DirChanged" }, {
    group = group,
    desc = "duet: draw the notes in the windows that show their files",
    callback = on_window_event,
  })
  -- :diffthis and :diffoff fire DiffUpdated, not OptionSet.
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "diff",
    desc = "duet: leave the notes out of the diff windows",
    callback = schedule_refresh,
  })
  vim.api.nvim_create_autocmd("DiffUpdated", {
    group = group,
    desc = "duet: leave the notes out of the diff windows",
    callback = schedule_refresh,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    desc = "duet: write the lines of the notes of a buffer unloaded back, and drop them",
    callback = function(ev)
      for _, entry in ipairs(of_buf(ev.buf)) do
        drop(key(entry.root, entry.buf))
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufFilePost", {
    group = group,
    desc = "duet: draw the notes of a buffer's new file",
    callback = function(ev)
      for _, entry in ipairs(of_buf(ev.buf)) do
        drop(key(entry.root, entry.buf))
      end
      schedule_refresh()
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    desc = "duet: drop the notes drawn in a buffer wiped out",
    callback = function(ev)
      for _, entry in ipairs(of_buf(ev.buf)) do
        drawn[key(entry.root, entry.buf)] = nil
        entry.annotator:detach()
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = group,
    desc = "duet: write the lines of the notes back to the store",
    callback = function(ev)
      for _, entry in ipairs(of_buf(ev.buf)) do
        local ok, err = pcall(entry.annotator.relined, entry.annotator, ev.buf, ev.event == "TextChanged")
        if not ok then
          require("duet.log").warn("notes: cannot follow the edit of %s: %s", entry.file, err)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    desc = "duet: move the notes of a file read again to where their text is",
    callback = function(ev)
      local drift = require("duet.notes.drift")
      drift.new_file(ev.buf, false)
      for _, entry in ipairs(of_buf(ev.buf)) do
        -- Not written back: the reload left the marks where they were, not with their lines.
        -- The annotator stays, so a note's input open stays too. Checked even when 'modified'
        -- is still set (W12's "Load"): the buffer holds the file as read.
        entry.annotator:reset()
        drift.warn(drift.check(entry.annotator.store, entry.file, entry.buf))
        show(entry)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufNewFile", {
    group = group,
    desc = "duet: a note of a new file, not written yet, is not stale",
    callback = function(ev)
      require("duet.notes.drift").new_file(ev.buf, true)
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    desc = "duet: take the lines of the notes of a file written as their reference",
    callback = function(ev)
      local name = vim.api.nvim_buf_get_name(ev.buf)
      -- Written to another file (`:w other.lua`): the notes' file did not change.
      if vim.fn.fnamemodify(ev.match, ":p") ~= vim.fn.fnamemodify(name, ":p") then
        return
      end
      require("duet.notes.drift").new_file(ev.buf, false)
      for _, entry in ipairs(of_buf(ev.buf)) do
        local annotator = entry.annotator
        local ok, err = pcall(function()
          annotator:sync_all()
          if
            require("duet.notes.drift").written(annotator.store, entry.file, entry.buf, function(id)
              return annotator:is_kept(id)
            end)
          then
            annotator:render()
          end
        end)
        if not ok then
          require("duet.log").warn("notes: cannot take the lines of %s: %s", entry.file, err)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("FileChangedShellPost", {
    group = group,
    desc = "duet: draw the notes of a file changed outside Neovim; those of a file gone are stale",
    callback = function(ev)
      local drift = require("duet.notes.drift")
      for _, entry in ipairs(of_buf(ev.buf)) do
        local newly = drift.check_missing(entry.annotator.store, entry.root)
        drift.warn(newly)
        entry.annotator:render()
        if #newly > 0 then
          schedule_refresh()
        end
      end
    end,
  })
  schedule_refresh()
end

---The annotator of the notes in window `win` (its project's, on its buffer), made when there is
---none, and drawn. The window must take notes (duet.notes.place()).
---@param win integer
---@return duet.review.Annotator|nil
---@return string|nil err the project's notes cannot be read
function M.annotator(win)
  local notes = require("duet.notes")
  local buf = vim.api.nvim_win_get_buf(win)
  local root = notes.root(win)
  local entry = drawn[key(root, buf)]
  if not entry then
    local file = notes.file_of(buf, root)
    if not file then
      return nil, "notes: this buffer has no file"
    end
    local store, err = notes.store(root)
    if not store then
      return nil, err
    end
    entry = make(root, buf, file, store)
  end
  show(entry)
  return entry.annotator
end

---Write the lines the notes of `root` moved to in their buffers back to the store now (an edit's
---TextChanged may not have come yet).
---@param root string
function M.sync(root)
  for _, entry in pairs(drawn) do
    if entry.root == root then
      entry.annotator:sync_all()
    end
  end
end

---Whether the notes' text is shown (toggle_text()).
---@return boolean
function M.text_shown()
  return not text_hidden
end

---Hide the notes' text, keeping their signs, in every window (also those that draw notes later),
---or show it again; then draw them again.
---@return boolean shown whether the text is shown now
function M.toggle_text()
  text_hidden = not text_hidden
  M.refresh()
  return not text_hidden
end

return M
