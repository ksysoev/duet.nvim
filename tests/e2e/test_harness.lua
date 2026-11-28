-- Checks of the e2e harness itself (tests/e2e/helpers.lua and the fake agent): what the
-- acceptance cases rely on.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local STALE = "artifacts from an earlier run are removed"
local stale_dir -- where the stale case's planted artifacts are
local saved_artifacts -- $DUET_E2E_ARTIFACTS of the run, while the planting runs elsewhere

local harness, child = e.new_set({
  hooks = {
    -- Plant what an earlier failed run of the stale case would have left, in a directory of
    -- its own: the run's artifacts directory is left alone.
    pre_once = function()
      saved_artifacts = vim.env.DUET_E2E_ARTIFACTS or false
      vim.env.DUET_E2E_ARTIFACTS = vim.fn.tempname()
      local case = vim.iter(MiniTest.current.all_cases):find(function(c)
        return c.desc[#c.desc] == STALE
      end)
      stale_dir = e.case_dir(assert(case, "no stale case"))
      vim.fn.mkdir(stale_dir, "p")
      local file = assert(io.open(vim.fs.joinpath(stale_dir, "screen.txt"), "w"))
      file:write("stale")
      file:close()
    end,
    -- Runs after the e2e pre_case, which removes the planted directory: from then on,
    -- failures go to the run's artifacts directory.
    pre_case = function()
      if saved_artifacts ~= nil then
        vim.env.DUET_E2E_ARTIFACTS = saved_artifacts or nil
        saved_artifacts = nil
      end
    end,
  },
})
T["harness"] = harness

harness[STALE] = function()
  eq(vim.uv.fs_stat(stale_dir), nil)
  eq(child.is_running(), true)
end

---Send bytes straight into the agent's terminal, as a terminal sends keys.
---@param bytes string
local function send_keys(bytes)
  child.lua("vim.api.nvim_chan_send(require('duet.terminal').current().job, ...)", { bytes })
end

-- The fake agent's parser: an SS3 key (F1), a backspace over a two-byte character, and
-- escape sequences that never end (a lone ESC, `ESC [`, `ESC O`), each dropped before the
-- next key comes.
harness["the fake agent parses keys as a terminal sends them"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  send_keys("\27OPx" .. "\195\169\127y" .. "\27")
  e.wait_for_event(child, "escape dropped", 1)
  send_keys("z\27[")
  e.wait_for_event(child, "escape dropped", 2)
  send_keys("w\27O")
  e.wait_for_event(child, "escape dropped", 3)
  send_keys("v\r")
  e.wait_for_terminal(child, "echo: xyzwv")
  eq(e.record(child), "\27OPx\195\169\127y\27z\27[w\27Ov\r")
end

-- Control characters in a paste are shown, not written to the terminal as they are.
harness["the fake agent shows control characters of a paste"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  send_keys("\27[200~a\tb\27c\13d\27[201~")
  e.wait_for_terminal(child, "fake> a b^[c^Md")
  send_keys("\r")
  e.wait_for_event(child, "submit")
  -- The terminal shows the tab as blanks.
  e.wait_for_terminal(child, "echo: a")
  local echo = vim.iter(e.terminal_lines(child)):find(function(line)
    return vim.startswith(line, "echo: ")
  end)
  eq(echo:match("^echo: a%s+b%^%[c%^Md$") ~= nil, true)
end

harness["case directories"] = MiniTest.new_set({
  parametrize = {
    -- Same first 100 characters once sanitized: only the hash tells them apart.
    { { desc = { "file", ("x"):rep(120) .. "a" } }, { desc = { "file", ("x"):rep(120) .. "b" } } },
    -- Same description, other parameters.
    { { desc = { "file", "case" }, args = { 1 } }, { desc = { "file", "case" }, args = { 2 } } },
    -- Names that sanitize to the same text.
    { { desc = { "file", "a b" } }, { desc = { "file", "a/b" } } },
  },
})

harness["case directories"]["differ between cases"] = function(a, b)
  local dir_a, dir_b = e.case_dir(a), e.case_dir(b)
  eq(dir_a ~= dir_b, true)
  for _, dir in ipairs({ dir_a, dir_b }) do
    eq(vim.fs.dirname(dir), (vim.fs.normalize(e.artifacts_dir()):gsub("/$", "")))
    eq(#vim.fs.basename(dir) <= 113, true)
  end
end

-- Text the agent prints at start without a newline stays on screen: the prompt goes below.
local print_set, print_child = e.new_set({ agent_env = { FAKE_AGENT_PRINT = "a.lua:2" } })
T["print"] = print_set

print_set["keeps printed text without a newline when the prompt is drawn"] = function()
  e.cmd(print_child, "Duet")
  e.wait_for_event(print_child, "ready")
  e.wait_for_terminal(print_child, "fake>")
  local lines = vim.tbl_filter(function(line)
    return line ~= ""
  end, e.terminal_lines(print_child))
  eq(lines, { "a.lua:2", "fake> " })
end

return T
