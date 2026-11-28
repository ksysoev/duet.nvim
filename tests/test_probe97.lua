-- TEMP (#97): start a terminal in a 20-row split that prints TOP, 80 lines and END, many
-- times, and record whether the buffer still holds TOP once END shows. PROBE_KIND picks how
-- the terminal starts: "plain" (jobstart only), "named" (plus what duet's setup_buffer does
-- to the buffer) or "duet" (a duet session). Not for merging.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")

local child = h.new_child()
local N = tonumber(vim.env.PROBE_N or "100")
local KIND = vim.env.PROBE_KIND or "duet"
local out = assert(io.open(vim.env.PROBE_OUT or "probe.txt", "a"))

local function start()
  child.setup()
  child.o.columns, child.o.lines = 200, 120
  child.lua([[
    _G.T = require("duet.terminal")
    _G.where = function(buf, needle)
      for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if l == needle then return i end
      end
      return 0
    end
  ]])
end

local T = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

local cases = {}
for i = 1, N do
  cases[i] = { i }
end

T["probe"] = MiniTest.new_set({ parametrize = cases })

T["probe"][KIND] = function(i)
  local r = child.lua(
    [[
    local kind = ...
    local script = "echo TOP; i=1; while [ $i -le 80 ]; do echo line $i; i=$((i+1)); done; echo END; exec cat"
    local buf
    local t0 = vim.uv.hrtime()
    if kind == "duet" then
      h.fake_agent({ name = "tall", cmd = { "sh", "-c", script } })
      require("duet").setup({ agent = "tall" })
      vim.cmd("20split")
      local s = assert(T.Session.new(require("duet.agents").get("tall"), { win = vim.api.nvim_get_current_win() }))
      buf = s.buf
    elseif kind == "gated" then
      vim.cmd("20split")
      vim.cmd("enew")
      buf = vim.api.nvim_get_current_buf()
      local job = vim.fn.jobstart({ "sh", "-c", "read go; printf '\\033[2J\\033[H'; " .. script }, { term = true })
      vim.fn.chansend(job, "\n")
    else
      vim.cmd("20split")
      vim.cmd("enew")
      buf = vim.api.nvim_get_current_buf()
      vim.fn.jobstart({ "sh", "-c", script }, { term = true })
      if kind == "named" then
        vim.api.nvim_buf_set_name(buf, "duet://probe/1")
        vim.bo[buf].bufhidden = "hide"
        vim.bo[buf].buflisted = false
        vim.bo[buf].filetype = "duet_terminal"
      end
    end
    local function has_end()
      return where(buf, "END") > 0
    end
    local ok = vim.wait(5000, has_end, 10)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return {
      ok = ok,
      ms = (vim.uv.hrtime() - t0) / 1e6,
      top = where(buf, "TOP"),
      fin = where(buf, "END"),
      count = #lines,
      head = lines[1],
      winh = vim.api.nvim_win_get_height(0),
    }
  ]],
    { KIND }
  )
  local verdict = (r.ok and r.top == 1) and "PASS" or "FAIL"
  out:write(("%s %d %s %s\n"):format(KIND, i, verdict, vim.json.encode(r)))
  out:flush()
end

return T
