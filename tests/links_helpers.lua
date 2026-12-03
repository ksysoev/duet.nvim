-- Shared by the links tests that drive a child Neovim (tests/test_links*.lua): a child in a
-- temporary repo with a fake agent, and helpers several files use. Not a test file.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")

local M = {}

-- A child in a temporary repo, with a notify recorder and a fake agent that prints `out`. Returns the repo.
function M.start(child)
  local root = h.tmp_git_repo({
    ["lua/duet/init.lua"] = table.concat(
      vim.tbl_map(function(n)
        return "line " .. n
      end, vim.fn.range(1, 40)),
      "\n"
    ) .. "\n",
    ["a.lua"] = "a\n",
    ["b.lua"] = "b\n",
    ["c.lua"] = "c\n",
  })
  child.setup()
  child.o.columns, child.o.lines = 200, 50
  child.fn.chdir(root)
  child.lua([[
    _G.T = require("duet.terminal")
    _G.L = require("duet.links")
    _G.agent = function(script, opts)
      h.fake_agent({ script = script .. "; cat" })
      local base = { agent = "fake", terminal = { auto_insert = false } }
      require("duet").setup(vim.tbl_deep_extend("force", base, opts or {}))
      _G.s = assert(T.open())
    end
    -- Wait for `needle` in the terminal and put the cursor on it.
    _G.cursor_on = function(needle)
      local row, col
      wait(function()
        for i, line in ipairs(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)) do
          col = line:find(needle, 1, true)
          if col then
            row = i
            return true
          end
        end
      end)
      assert(row, "not in the terminal: " .. needle)
      vim.api.nvim_set_current_win(s:window())
      vim.api.nvim_win_set_cursor(0, { row, col - 1 })
      return row
    end
    _G.where = function()
      return {
        name = vim.api.nvim_buf_get_name(0),
        line = vim.fn.line("."),
        col = vim.fn.col("."),
        terminal = vim.bo.buftype == "terminal",
      }
    end
  ]])
  return root
end

function M.agent(child, script, opts)
  child.lua("_G.agent(...)", { script, opts or {} })
end

---Show `file` in the current window, with 'winfixbuf' set when `pinned`. Returns the
---window.
---@param child table MiniTest child Neovim
---@param file string
---@param pinned? boolean
---@return integer
function M.show_code(child, file, pinned)
  child.cmd("edit " .. file)
  child.wo.winfixbuf = pinned == true
  return child.lua_get("vim.api.nvim_get_current_win()")
end

-- Skip the test when this Neovim does not report OSC 8 with TermRequest: no span appears.
function M.require_osc8(child)
  local seen = child.lua_get([[wait(function()
    return #vim.api.nvim_buf_get_extmarks(s.buf, vim.api.nvim_create_namespace("duet.links.osc8"), 0, -1, {}) > 0
  end, 1000)]])
  if not seen then
    MiniTest.skip("TermRequest does not report OSC 8 on Neovim " .. tostring(child.lua_get("vim.version()")))
  end
  -- Let the spans settle: their text is taken on a 30 ms timer, with no state to watch.
  child.lua("h.settle(100)")
end

---printf commands that print an OSC 8 hyperlink to `target` with `text`, between
---`before` and `after`.
function M.osc8(target, text, before, after)
  return ("printf '%s\\033]8;;%s\\033\\\\%s\\033]8;;\\033\\\\%s\\n'"):format(before or "", target, text, after or "")
end

return M
