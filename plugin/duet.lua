-- duet.nvim entry point. Only defines the :Duet command; every module is loaded on first use.

if vim.g.loaded_duet then
  return
end
vim.g.loaded_duet = true

if vim.fn.has("nvim-0.11") == 0 then
  vim.notify("[duet] requires Neovim >= 0.11", vim.log.levels.WARN)
  return
end

vim.api.nvim_create_user_command("Duet", function(opts)
  require("duet.commands").run(opts)
end, {
  nargs = "*",
  range = true,
  bang = true,
  desc = "duet.nvim: pair with AI coding agents",
  complete = function(arglead, cmdline, cursorpos)
    return require("duet.commands").complete(arglead, cmdline, cursorpos)
  end,
})

-- <Plug>(duet-<name>) mappings for the user's own keys (:help duet-plug). Each runs a :Duet
-- command with <Cmd>, so Visual mode stays on until the command has captured the selection.
-- Toggle and close are Terminal-mode ones too, so a user's key hides the agent from its terminal;
-- question too, so a key reaches the question popup from the agent's terminal.
local plugs = {
  { "toggle", { "n", "t" }, "Duet toggle", "toggle the agent terminal" },
  { "open", "n", "Duet open", "open and focus the agent terminal" },
  { "close", { "n", "t" }, "Duet close", "hide the agent terminal" },
  { "restart", "n", "Duet restart", "restart the agent" },
  { "send", { "n", "x" }, "Duet send", "send a prompt you type" },
  { "send-selection", "x", "Duet send -i {selection}", "send a prompt about the selection" },
  { "ask", { "n", "x" }, "Duet ask", "ask with a prompt template" },
  { "review", "n", "Duet review", "review the changes" },
  { "annotate", "n", "Duet annotate", "annotate the buffer" },
  { "explain", "n", "Duet explain", "ask for an explanation of the changes" },
  { "history", "n", "Duet history", "list shown documents and past reviews" },
  { "question", { "n", "t" }, "Duet question", "focus the question that waits for your answer" },
  { "note-add", { "n", "x" }, "Duet note add", "add a note on the line or the selected lines" },
  { "note-file", "n", "Duet note file", "add a note on the whole file" },
  { "note-edit", "n", "Duet note edit", "edit the note under the cursor" },
  { "note-delete", "n", "Duet note delete", "delete the note under the cursor" },
  { "note-next", "n", "Duet note next", "jump to the next note" },
  { "note-prev", "n", "Duet note prev", "jump to the previous note" },
  { "note-toggle", "n", "Duet note toggle", "hide or show the notes' comments" },
}
for _, plug in ipairs(plugs) do
  local name, modes, command, desc = plug[1], plug[2], plug[3], plug[4]
  vim.keymap.set(modes, ("<Plug>(duet-%s)"):format(name), ("<Cmd>%s<CR>"):format(command), { desc = "duet: " .. desc })
end

-- An operator: the expr mapping sets 'operatorfunc' and returns g@, so `.` repeats it.
vim.keymap.set("n", "<Plug>(duet-send-op)", function()
  vim.o.operatorfunc = "v:lua.require'duet.send'.operator"
  return "g@"
end, { expr = true, desc = "duet: send a prompt about the text of a motion" })

-- Notes saved in an earlier session (:help duet-notes) are drawn once a file opens: the first
-- window that shows a buffer looks whether the notes' directory holds any file, and only then
-- loads the module that draws them. Without notes, no duet module loads.
vim.api.nvim_create_autocmd("BufWinEnter", {
  group = vim.api.nvim_create_augroup("duet.notes.restore", { clear = true }),
  desc = "duet: draw the notes saved in an earlier session",
  callback = function()
    local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "duet", "notes")
    local handle = vim.uv.fs_scandir(dir)
    if not (handle and vim.uv.fs_scandir_next(handle)) then
      return
    end
    require("duet.notes.draw").start()
    -- Deleted: from now on duet.notes.draw follows the windows.
    return true
  end,
})
