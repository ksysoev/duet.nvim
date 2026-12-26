---@brief `:edit` a file in the current window for |duet.open.open()|, and say how it
--- went. Putting the editor back after a failure is duet.open.txn's.

local M = {}

-- Counts the calls of M.edit(), so that each has its own augroup: an `:edit` nested in an
-- autocommand of another one would otherwise clear and delete the outer one's.
local calls = 0

---@alias duet.open.Outcome
---| "opened" the window shows the file
---| "left" `:edit` failed after leaving the window's buffer (e.g. in BufReadCmd): the
---window shows a buffer for the file, or its own empty one renamed (the rollback puts
---the window's own back)
---| "interrupted" not opened after an interrupt (CTRL-C, or Abort at the swap file's
---ATTENTION prompt)
---| "quit" not opened after an answer to the swap file's ATTENTION prompt (Quit)
---| "kept" `:edit` failed without leaving the window's buffer (e.g. 'autowriteall' could
---not write it)
---| "closed" an autocommand closed the window during `:edit`

---Whether there is a buffer for the file `abs` (see facts.names_file()), and none is
---loaded.
---@param abs string normalized absolute path
---@return boolean
local function not_loaded(abs)
  local names_file = require("duet.open.facts").names_file
  local found = false
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if names_file(b, abs) then
      if vim.api.nvim_buf_is_loaded(b) then
        return false
      end
      found = true
    end
  end
  return found
end

---`:edit` `abs` in `win`, the current window. It leaves the alternate file and the
---jumplist alone unless the window left its buffer. A document it leaves (`document`) is
---never the alternate file, and is a jump back only from inside its window.
---@param win integer
---@param abs string normalized absolute path
---@param document? "inside"|"outside" the window is a document's (|duet.show()|), and the
---request came from inside it or from elsewhere
---@return duet.open.Outcome outcome
---@return string|nil err when not "opened"
function M.edit(win, abs, document)
  local names_file = require("duet.open.facts").names_file
  local buf = vim.api.nvim_win_get_buf(win)
  local name = vim.api.nvim_buf_get_name(buf)
  -- 'confirm' would ask to save when 'autowriteall' can't write the buffer: without it
  -- `:edit` fails with E37 and another window is tried (see |duet-links|). No OptionSet.
  local confirm = vim.o.confirm and vim.o.autowriteall and vim.bo[buf].modified
  if confirm then
    vim.cmd("noautocmd set noconfirm")
  end
  -- Whether the swap file's ATTENTION prompt came up: only then may the file be left
  -- unloaded by the user's answer. v:swapchoice is left alone.
  local swapped = false
  calls = calls + 1
  local group = vim.api.nvim_create_augroup("duet.open.edit." .. calls, { clear = true })
  -- Only for this file: an `:edit` nested in an autocommand may come up with its own. The
  -- event gives no buffer (ev.buf is 0): its file is <amatch>.
  vim.api.nvim_create_autocmd("SwapExists", {
    group = group,
    callback = function(ev)
      if require("duet.open.facts").name_is_file(ev.match, abs) then
        swapped = true
      end
    end,
  })
  -- The jump from where the window was, added once `:edit` leaves its buffer: past the
  -- checks that fail without leaving it (e.g. the 'autowriteall' write), where `:edit`
  -- would add it (see `keepjumps` below) and no API takes one entry out again. Not
  -- `once`: another window may leave the buffer first, in an autocommand.
  -- Not from a document the request did not come from: see open.lua's come_from_hidden().
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = buf,
    callback = function()
      if document ~= "outside" and vim.api.nvim_get_current_win() == win then
        vim.cmd("normal! m'")
      end
    end,
  })
  -- `keepalt`: a failed `:edit` leaves the alternate file as it was. `keepjumps`: and the
  -- jumplist, unless it left the buffer.
  local ok, err =
    pcall(vim.cmd.edit, { args = { vim.fn.fnameescape(abs) }, mods = { keepalt = true, keepjumps = true } })
  vim.api.nvim_del_augroup_by_id(group)
  -- Unless an autocommand set it meanwhile.
  if confirm and not vim.o.confirm then
    vim.cmd("noautocmd set confirm")
  end
  -- Closed by an autocommand (e.g. `close` in BufReadPost): the file is not shown, whether
  -- `:edit` failed or not, and there is no window left to try again in.
  if not vim.api.nvim_win_is_valid(win) then
    -- What `:edit` reported, e.g. the autocommand's error, is kept.
    return "closed", "an autocommand closed the window" .. (ok and "" or ": " .. tostring(err))
  end
  local shown = vim.api.nvim_win_get_buf(win)
  local kept = shown == buf and vim.api.nvim_buf_get_name(buf) == name
  -- Whether the file is not shown in the window: it kept its buffer, or Quit or Abort at
  -- the swap file's ATTENTION prompt left the file's buffer unloaded, and the window a new
  -- empty one when `:edit` had reused its own (an empty one, renamed). Not for a
  -- directory, whose buffer a file explorer may delete.
  local not_shown = kept
    or (
      swapped
      and not (vim.api.nvim_buf_is_loaded(shown) and names_file(shown, abs))
      and vim.fn.isdirectory(abs) == 0
      and not_loaded(abs)
    )
  -- When the window did leave its buffer for the file, that one is the alternate file, as
  -- `:edit` sets it (setreg() does not list it). Not a document: the window keeps its own.
  if not document and not not_shown and shown ~= buf and vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_win_call(win, function()
      vim.fn.setreg("#", buf)
    end)
  end
  if not not_shown then
    if ok then
      return "opened"
    end
    -- A failure after `:edit` left the buffer is the file's: another window would only
    -- show that.
    return "left", tostring(err)
  end
  if ok then
    -- Quit chosen for the swap file's ATTENTION prompt by a SwapExists autocommand
    -- (v:swapchoice). Typed at the prompt, it makes `:edit` fail with E325.
    return "quit", ":edit did not open it"
  end
  err = tostring(err)
  -- An interrupt (CTRL-C, or Abort at the swap file's ATTENTION prompt), or any answer to
  -- that prompt (Quit fails with E325), is the user's, not to be asked again.
  if err:find("Keyboard interrupt", 1, true) then
    return "interrupted", err
  end
  if swapped then
    return "quit", err
  end
  return "kept", err
end

return M
