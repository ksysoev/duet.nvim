-- Shared by the terminal tests that drive a child Neovim (tests/test_terminal_*.lua): the
-- child set-up with its globals, a fake adapter and the waits they share. Not a test file.
local h = dofile("tests/helpers.lua")

local M = {}

-- Start a child with its own stdpaths, a notify recorder and a fake adapter.
function M.start(child)
  child.setup()
  -- Wide enough for the default 80-column panel next to a code window.
  child.o.columns, child.o.lines = 200, 50
  child.lua([[
    -- Register a fake adapter. `files` are names inside the run dir, or absolute paths.
    _G.fake = function(name, cmd, files, opts)
      h.fake_agent({ name = name, cmd = cmd, files = files, env = { FAKE = "1" } })
      require("duet").setup(vim.tbl_deep_extend("force", { agent = name }, opts or {}))
    end
    _G.T = require("duet.terminal")
    _G.run_root = require("duet.launch").run_root
    -- The terminal's text with lines joined, so wrapped output reads as one line.
    _G.text = function(id)
      return h.terminal_text(T.get(id).buf)
    end
    -- The size the user gave the split in `win` by hand, or nil.
    _G.hand = function(win)
      return (vim.w[win].duet_hand or {}).size
    end
    _G.running = function(job)
      return vim.fn.jobwait({ job }, 0)[1] == -1
    end
    -- Names of the entries in the run root, sorted.
    _G.run_entries = function()
      local entries = {}
      for name in vim.fs.dir(run_root()) do
        entries[#entries + 1] = name
      end
      table.sort(entries)
      return entries
    end
  ]])
end

function M.fake(child, name, cmd, files, opts)
  child.lua("_G.fake(...)", { name, cmd, files or {}, opts or {} })
end

M.CAT = { "sh", "-c", "cat" }

-- The child's mode once it settles. A mode change (startinsert, stopinsert) takes effect
-- when the child is back in its main loop, after the call that asked for it returns, and
-- nvim_get_mode() answers at once, so poll from here instead of reading it once.
function M.mode_becomes(child, want)
  local mode
  vim.wait(h.timeout(2000), function()
    mode = child.api.nvim_get_mode().mode
    return mode == want
  end, 10)
  return mode
end

-- Leave the command-line window with <C-c> and wait from here until it has closed (#273).
-- Never with a wait in the child: a typed <C-c> sets got_int at once, and a vim.wait() that
-- runs in the child before the key is read returns on it and takes the key, so the window
-- stays open. (Not `:quit` either: where the window allows a stop to close the terminal's
-- window, from Neovim 0.13, it can be the last one, and `:quit` there quits Neovim.)
---@param child table MiniTest child Neovim
---@return boolean closed
function M.leave_cmdwin(child)
  child.type_keys("<C-c>")
  return vim.wait(h.timeout(), function()
    return child.fn.getcmdwintype() == ""
  end, 10)
end

return M
