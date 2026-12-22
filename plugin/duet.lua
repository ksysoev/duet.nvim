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
