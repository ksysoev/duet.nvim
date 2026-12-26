---@brief Notes: annotations in the revdiff format left on the lines of the files you work on, in
--- your own code windows, across files, then sent to the project's agent as one prompt
--- (|duet-notes|). One set per project root (the git root of a window's current directory, else
--- that directory: the root agent sessions use), kept in a duet.Store saved under
--- `stdpath("state")/duet/notes/` and merged with other editors' saves as a review's annotations
--- are. They are drawn by duet.notes.draw; this module has the stores, `:Duet note` and the send,
--- the quickfix list of the notes and the jumps from one to the next across files. Notes sent or
--- cleared are saved in the review history (duet.history, `kind: notes`). A note whose lines
--- are gone from its file is stale (duet.notes.drift): `[stale]` in the quickfix list, still
--- sent at its old place.

local util = require("duet.util")

local M = {}

local USAGE = "notes: usage: :Duet note add|file|edit|delete|list|next|prev|send|clear|toggle"

-- The words of :Duet note, in the order <Tab> offers them.
local WORDS = { "add", "file", "edit", "delete", "list", "next", "prev", "send", "clear", "toggle" }

-- The title of the quickfix list of the notes: a later `:Duet note list` replaces the list that
-- has it.
local TITLE = "duet notes"

-- Where the last :Duet note next|prev went, while the cursor stays there: a file-level note is
-- shown on line 1, which would come after it.
---@type { root: string, id: integer, win: integer, row: integer, file: string }|nil
local last_jump

-- The roots whose notes are being sent, until the send ends (its on_done).
---@type table<string, true>
local sending = {}

-- The stores whose merges draw the notes again, once each.
---@type table<duet.Store, true>
local watched = setmetatable({}, { __mode = "k" })

---The directory the notes are saved in: `stdpath("state")/duet/notes`.
---@return string
function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "duet", "notes")
end

---The project root of window `win` (default the current one): the root of its current directory
---(duet.terminal.root()).
---@param win? integer 0 or nil for the current window
---@return string
function M.root(win)
  if win == nil or win == 0 then
    win = vim.api.nvim_get_current_win()
  end
  local tab = vim.api.nvim_tabpage_get_number(vim.api.nvim_win_get_tabpage(win))
  return require("duet.terminal").root(vim.fn.getcwd(win, tab))
end

---The file of `buf` as its notes in the project at `root` name it: relative to the root, absolute
---outside it; nil for a buffer with no file (util.file_path()).
---@param buf integer
---@param root string
---@return string|nil
function M.file_of(buf, root)
  local path = util.file_path(buf)
  if not path then
    return nil
  end
  return (util.relpath(path, root))
end

---The absolute path of the file a note of the project at `root` names `file` (file_of()'s inverse).
---@param file string
---@param root string
---@return string
function M.path(file, root)
  if vim.fn.isabsolutepath(file) == 1 then
    return file
  end
  return vim.fs.joinpath(root, file)
end

---Mark stale the notes of the project at `root` whose file is gone (duet.notes.drift), with a
---warning, and draw them again when one went stale.
---@param store duet.Store
---@param root string
local function check_missing(store, root)
  local drift = require("duet.notes.drift")
  local newly = drift.check_missing(store, root)
  drift.warn(newly)
  if #newly > 0 then
    require("duet.notes.draw").refresh()
  end
end

---The notes of the project at `root`, opened (or the one open). On its first open, a merge that
---takes notes from another editor's save draws them again.
---@param root string
---@return duet.Store|nil store
---@return string|nil err its saved file cannot be read
function M.store(root)
  local store_mod = require("duet.review.store")
  local store, err = store_mod.Store.new(store_mod.key(root, "notes"), { dir = M.dir() })
  if not store then
    return nil, err
  end
  if not watched[store] then
    watched[store] = true
    store:on_merge(function()
      require("duet.notes.draw").refresh()
    end)
  end
  return store
end

---Whether window `win` takes notes: it shows a buffer with a real file (no scratch buffer,
---terminal, or `duet://` buffer), in a code window that does not float, is not a review's and is
---not a document the agent showed.
---@param win integer
---@return boolean|nil ok
---@return string|nil err why not, for the user
function M.place(win)
  local buf = vim.api.nvim_win_get_buf(win)
  if util.file_path(buf) == nil or not util.is_code(buf) then
    return nil, "notes: this buffer has no file: a note goes on the lines of a file"
  end
  if util.is_float(win) then
    return nil, "notes: not in a floating window"
  end
  if not util.is_code_window(win) then
    return nil, "notes: not in a document the agent showed: open its file to take notes on it"
  end
  local ui = package.loaded["duet.review.ui"]
  if ui and ui.is_review_window(win) then
    return nil, "notes: not in a review: annotate it with the review's keys"
  end
  -- Not drawn there (duet.notes.draw): their virtual lines would put the diff out of line.
  if vim.wo[win].diff then
    return nil, "notes: not in a diff window: take notes on the file in a window without 'diff'"
  end
  return true
end

---Whether Visual mode is on.
---@return boolean
local function in_visual()
  return vim.fn.mode():match("^[vV\22]") ~= nil
end

---Run `fn` with the annotator of the current window, when it takes notes (place()).
---@param fn fun(annotator: duet.review.Annotator)
---@return boolean|nil ok
---@return string|nil err
local function with_annotator(fn)
  local win = vim.api.nvim_get_current_win()
  local ok, err = M.place(win)
  if not ok then
    if in_visual() then
      vim.cmd("normal! \27")
    end
    return nil, err
  end
  local annotator, annotator_err = require("duet.notes.draw").annotator(win)
  if not annotator then
    return nil, annotator_err
  end
  fn(annotator)
  return true
end

---The agent session of the project at `root`: a running one, the target session
---(duet.terminal.target()) first when it is the project's, else the project's most recently used
---one. Never started.
---@param root string
---@return duet.Session|nil
---@return string|nil err none runs: none at all, or the best one has exited
local function session_of(root)
  local terminal = require("duet.terminal")
  local target = terminal.target()
  local candidates = {} ---@type duet.Session[]
  if target and target.root == root and not target.side then
    candidates[1] = target
  end
  for _, session in ipairs(terminal.list({ side = false })) do
    if session.root == root and session ~= target then
      candidates[#candidates + 1] = session
    end
  end
  for _, session in ipairs(candidates) do
    if session:is_running() then
      return session
    end
  end
  if #candidates == 0 then
    return nil, "notes: no agent runs in this project: :Duet open starts one"
  end
  return nil, ("notes: %s has exited: :Duet open shows its output"):format(candidates[1].agent.name)
end

---Save notes sent or cleared in the review history (duet.history, `kind: notes`, scope
---`notes`), unless there are none or `history.enabled` is false. A failure is logged and shown,
---never raised.
---@param root string
---@param outcome duet.history.Outcome
---@param text string their revdiff text
---@param agent? string the agent's name
local function record(root, outcome, text, agent)
  if text == "" or not require("duet.config").get().history.enabled then
    return
  end
  local ok, path, err = pcall(require("duet.history").record, {
    root = root,
    scope = "notes",
    agent = agent,
    outcome = outcome,
    text = text,
    kind = "notes",
  })
  if not ok or not path then
    local line = ok and (err or "history: cannot save the notes")
      or util.error_line("history: cannot save the notes", path)
    require("duet.log").warn("%s", line)
    util.notify(line, vim.log.levels.WARN)
  end
end

---@param n integer
---@return string
local function count(n)
  return ("%d note%s"):format(n, n == 1 and "" or "s")
end

---The notes of `sent` that are in `store` with the text they were sent with: one whose text an
---edit changed while the send waited (its new text never went) is left out, so it is kept. One
---that only moved with the lines (an edit above it) went, and is cleared.
---@param store duet.Store
---@param sent duet.Annotation[]
---@param root string
---@return duet.Annotation[]
local function unchanged(store, sent, root)
  require("duet.notes.draw").sync(root)
  local now = {} ---@type table<string, duet.Annotation>
  for a in store:each() do
    now[a.uid] = a
  end
  local out = {}
  for _, a in ipairs(sent) do
    local b = now[a.uid]
    if b and b.text == a.text and b.file == a.file then
      out[#out + 1] = a
    end
  end
  return out
end

---`:Duet note send`: every note of the current project, as one prompt (as a review's annotations
---go: duet.review.deliver.review_prompt()), to the project's running agent; then they are cleared
---(those handed over, unless changed while the send waited). With `paste`, the prompt is only
---pasted. A send that fails keeps them; a second send while one waits is refused. The send is
---saved in the review history when it ends: `submit` (also when left pasted), `failed` when the
---notes are kept.
---@param paste boolean
---@return boolean|nil ok
---@return string|nil err
local function send(paste)
  local draw = require("duet.notes.draw")
  local root = M.root()
  if sending[root] then
    return nil, "notes: the notes are being sent: wait until the agent has them"
  end
  local store, err = M.store(root)
  if not store then
    return nil, err
  end
  draw.sync(root)
  check_missing(store, root)
  local list = store:list()
  if #list == 0 then
    util.notify("notes: no notes, nothing sent")
    return true
  end
  local session, session_err = session_of(root)
  if not session then
    return nil, session_err
  end
  local deliver = require("duet.review.deliver")
  local text = require("duet.review.format").format(list)
  local prompt = deliver.review_prompt(text, list, session.agent)
  local agent = session.agent.name
  ---@param send_err? string
  ---@param info? duet.SendInfo
  local function done(send_err, info)
    sending[root] = nil
    local pasted = info ~= nil and info.pasted == true
    if send_err and not pasted then
      record(root, "failed", text, agent)
      util.notify(("notes: sending the notes failed: %s; they are kept"):format(send_err), vim.log.levels.ERROR)
      return
    end
    record(root, "submit", text, agent)
    local cleared, clear_err = store:clear(unchanged(store, list, root))
    draw.refresh()
    if not cleared then
      util.notify(util.error_line("notes", clear_err), vim.log.levels.ERROR)
    end
    if send_err then
      util.notify(
        ("notes: %s; the notes are in its input box: press Enter there to send them"):format(send_err),
        vim.log.levels.WARN
      )
    elseif paste then
      util.notify(("notes: pasted %s into the agent's input box"):format(count(#list)))
    else
      util.notify(("notes: sent %s to the agent"):format(count(#list)))
    end
  end
  sending[root] = true
  local ok, send_err = require("duet").send(prompt, { session = session, submit = not paste, on_done = done })
  if not ok then
    sending[root] = nil
    record(root, "failed", text, agent)
  end
  return ok, send_err
end

---`:Duet note clear`: remove every note of the current project, once confirmed; the notes cleared
---are saved in the review history (`discard`).
---@return boolean|nil ok
---@return string|nil err
local function clear()
  local draw = require("duet.notes.draw")
  local root = M.root()
  local store, err = M.store(root)
  if not store then
    return nil, err
  end
  draw.sync(root)
  local n = store:count()
  if n == 0 then
    util.notify("notes: no notes")
    return true
  end
  local prompt = ("Clear the %s of %s?"):format(count(n), vim.fn.fnamemodify(root, ":~"))
  vim.ui.select({ "Clear", "Keep" }, { prompt = prompt }, function(choice)
    if choice ~= "Clear" then
      return
    end
    draw.sync(root)
    local text = require("duet.review.format").format(store:list())
    local ok, clear_err = store:clear()
    draw.refresh()
    if not ok then
      util.notify(util.error_line("notes", clear_err), vim.log.levels.ERROR)
      return
    end
    local session = session_of(root)
    record(root, "discard", text, session and session.agent.name or nil)
    util.notify(("notes: cleared %s"):format(count(n)))
  end)
  return true
end

---The notes of the current window's project, their lines written back first, in the order they
---are sent (file, then line).
---@return duet.Annotation[]|nil list
---@return string|nil err the project's notes cannot be read
---@return string root
local function current_notes()
  local root = M.root()
  local store, err = M.store(root)
  if not store then
    return nil, err, root
  end
  require("duet.notes.draw").sync(root)
  check_missing(store, root)
  return store:list(), nil, root
end

---The number of the quickfix list titled TITLE in the stack, and its id; nil when there is none.
---@return integer|nil nr
---@return integer|nil id
local function own_list()
  for nr = 1, vim.fn.getqflist({ nr = "$" }).nr do
    local info = vim.fn.getqflist({ nr = nr, title = 1, id = 1 })
    if info.title == TITLE then
      return nr, info.id
    end
  end
  return nil
end

---`:Duet note list`: the notes of the current project in the quickfix list, one entry per note
---in the order they are sent, with its text's first line; the list duet made before is replaced
---(and made the current one) rather than another added. Opens the quickfix window. With no
---notes, says so and leaves the quickfix list alone.
---@return boolean|nil ok
---@return string|nil err
local function list()
  local notes, err, root = current_notes()
  if not notes then
    return nil, err
  end
  if #notes == 0 then
    util.notify("notes: no notes")
    return true
  end
  local items = {}
  for _, a in ipairs(notes) do
    items[#items + 1] = {
      filename = M.path(a.file, root),
      lnum = a.file_level and 1 or a.start_line,
      end_lnum = not a.file_level and a.end_line or nil,
      col = 1,
      text = (a.stale and "[stale] " or "") .. (util.first_line(a.text) or ""),
    }
  end
  local nr, id = own_list()
  if nr then
    vim.fn.setqflist({}, "r", { id = id, title = TITLE, items = items })
    local current = vim.fn.getqflist({ nr = 0 }).nr
    if nr < current then
      vim.cmd(("silent %dcolder"):format(current - nr))
    elseif nr > current then
      vim.cmd(("silent %dcnewer"):format(nr - current))
    end
  else
    vim.fn.setqflist({}, " ", { title = TITLE, items = items })
  end
  vim.cmd("copen")
  return true
end

---Whether note (or place) `a` comes before `b` in the order the notes are sent.
---@param a duet.AnnotationRecord
---@param b duet.AnnotationRecord
---@return boolean
local function before(a, b)
  return require("duet.review.format").compare(a, b)
end

---The note `step` (1 or -1) from the cursor in window `win` among `notes`: the next one after it
---(or the previous one before it), wrapping around. The cursor is the note the last jump went
---to while the cursor stays there, else line `row` of `buf`'s file.
---@param notes duet.Annotation[] in the order they are sent, not empty
---@param step integer
---@param win integer
---@param buf integer the buffer the cursor is in: the window's, or the one a document hides there
---@param row integer the cursor's line in `buf`
---@param root string
---@return duet.Annotation pick
---@return boolean wrapped the pick wrapped around from the cursor
local function pick_note(notes, step, win, buf, row, root)
  local file = M.file_of(buf, root)
  local cursor ---@type duet.AnnotationRecord|nil
  local last = last_jump
  if last and last.root == root and last.win == win and last.file == file and last.row == row then
    for _, a in ipairs(notes) do
      if a.id == last.id then
        cursor = a
      end
    end
  end
  -- A cursor on a line (not a note) is not after a note that starts on that line, nor before it,
  -- whatever its end line.
  local on_line = false
  if not cursor and file then
    cursor = { file = file, file_level = false, side = " ", start_line = row, text = "" }
    on_line = true
  end
  ---@param a duet.Annotation
  ---@return boolean
  local function on_cursor(a)
    return on_line and a.file == file and not a.file_level and a.start_line == row
  end
  if not cursor then
    return step > 0 and notes[1] or notes[#notes], false
  end
  if step > 0 then
    for _, a in ipairs(notes) do
      if before(cursor, a) and not on_cursor(a) then
        return a, false
      end
    end
    return notes[1], true
  end
  for i = #notes, 1, -1 do
    if before(notes[i], cursor) and not on_cursor(notes[i]) then
      return notes[i], false
    end
  end
  return notes[#notes], true
end

---`:Duet note next|prev`: go to the next note (`step` 1) or the previous one (-1) of the current
---project, across its files in the order they are sent, wrapping around with a message. The
---note's file opens in the code window (util.code_window(), not a diff window nor a review's), the cursor on its first line (line
---1 for a file-level note), the jump in the jumplist. Without one, when a document took the tab's
---code window (util.hidden_code()), the note's file opens in the document's window, which is a code
---window then (the document stays in `:Duet history`): from elsewhere (the agent's terminal) the
---file it hides goes back there first, at its saved cursor, which the next note is picked from and
---the jump starts at; from inside the document, from the document's cursor, and the document is
---not the alternate file then. With no notes, says so and moves nothing.
---@param step integer
---@return boolean|nil ok
---@return string|nil err
local function jump(step)
  local notes, err, root = current_notes()
  if not notes then
    return nil, err
  end
  if #notes == 0 then
    util.notify("notes: no notes")
    return true
  end
  -- Not a diff window nor a review's: their layout would break, and they draw no notes.
  local win, found = util.code_window(function(id)
    local ui = package.loaded["duet.review.ui"]
    return not vim.wo[id].diff and not (ui and ui.is_review_window(id))
  end)
  local buf, row
  -- No code window: the document's window that took the tab's code window, entered from
  -- elsewhere (`hidden`) or from inside it (`in_doc`).
  local hidden, in_doc
  if found then
    buf, row = vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_cursor(win)[1]
  else
    hidden = util.hidden_code()
    if not hidden then
      return nil, "notes: no window to open the note's file in"
    end
    win = hidden.win
    in_doc = win == vim.api.nvim_get_current_win()
    if in_doc then
      -- From the document's own buffer and cursor, as in a code window.
      buf, row = vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_cursor(win)[1]
      hidden = nil
    else
      buf, row = hidden.buf, hidden.cursor[1]
    end
  end
  local a, wrapped = pick_note(notes, step, win, buf, row, root)
  vim.api.nvim_set_current_win(win)
  local was_doc = in_doc or hidden ~= nil
  if hidden then
    -- The file it hides goes back first, at its cursor, so that the jump starts there and the
    -- document is never the alternate file nor a jump back (CTRL-^, CTRL-O).
    local ok, back_err = pcall(function()
      vim.cmd(("keepjumps keepalt buffer %d"):format(hidden.buf))
      vim.api.nvim_win_set_cursor(win, hidden.cursor)
    end)
    if not ok then
      return nil, util.error_line("notes", back_err)
    end
  end
  vim.cmd("normal! m'")
  if M.file_of(vim.api.nvim_win_get_buf(win), root) ~= a.file then
    -- From inside the document, it is not the alternate file either.
    local edit = (in_doc and "keepalt edit " or "edit ") .. vim.fn.fnameescape(M.path(a.file, root))
    local ok, edit_err = pcall(vim.api.nvim_command, edit)
    if not ok then
      if hidden then
        require("duet.show").forget_window(win)
      end
      return nil, util.error_line("notes", edit_err)
    end
  end
  if was_doc then
    -- A code window now, as for a file opened there (duet.open); the document stays in the history.
    require("duet.show").forget_window(win)
  end
  local line = not a.file_level and a.start_line or 1
  line = math.max(1, math.min(line, vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))))
  vim.api.nvim_win_set_cursor(win, { line, 0 })
  vim.cmd("normal! zv")
  last_jump = { root = root, id = a.id, win = win, row = line, file = a.file }
  if wrapped then
    util.notify(step > 0 and "notes: back at the first note" or "notes: back at the last note")
  end
  return true
end

---`:Duet note toggle`: hide the notes' text, keeping their signs, or show it again.
---@return boolean ok
local function toggle()
  if require("duet.notes.draw").toggle_text() then
    util.notify("notes: comments shown")
  else
    util.notify("notes: comments hidden, signs kept")
  end
  return true
end

---What a word of :Duet note reads of the command's options (duet.CommandOpts).
---@class duet.notes.CmdOpts
---@field bang? boolean
---@field range? integer
---@field line1? integer
---@field line2? integer

---The words of :Duet note.
---@type table<string, fun(opts: duet.notes.CmdOpts): boolean|nil, string|nil>
local SUBCOMMANDS = {
  add = function(opts)
    return with_annotator(function(annotator)
      if in_visual() then
        annotator:add_visual()
      elseif (opts.range or 0) > 0 then
        annotator:add_range(opts.line1 or 1, opts.line2 or 1)
      else
        annotator:add_line()
      end
    end)
  end,
  file = function()
    return with_annotator(function(annotator)
      annotator:add_file()
    end)
  end,
  edit = function()
    return with_annotator(function(annotator)
      annotator:edit()
    end)
  end,
  delete = function()
    return with_annotator(function(annotator)
      annotator:delete()
    end)
  end,
  list = function()
    return list()
  end,
  next = function()
    return jump(1)
  end,
  prev = function()
    return jump(-1)
  end,
  send = function(opts)
    return send(opts.bang == true)
  end,
  clear = function()
    return clear()
  end,
  toggle = function()
    return toggle()
  end,
}

---`:Duet note add|file|edit|delete|list|next|prev|send|clear|toggle` (|:Duet-note|).
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd(args, opts)
  local run = SUBCOMMANDS[args[1] or ""]
  if not run then
    return nil, USAGE
  end
  if args[2] ~= nil then
    return nil, ("notes: %s takes no arguments"):format(args[1])
  end
  require("duet.notes.draw").start()
  local given = opts or {}
  return run({ bang = given.bang, range = given.range, line1 = given.line1, line2 = given.line2 })
end

---Complete `:Duet note`: its words, as the first one.
---@param arglead string
---@param args? string[] the complete words before it
---@return string[]
function M.complete(arglead, args)
  if args and #args > 0 then
    return {}
  end
  return vim.tbl_filter(function(word)
    return vim.startswith(word, arglead)
  end, WORDS)
end

return M
