-- TEMP (#97): run "follow the tallest window showing the terminal" many times and record
-- what is_ready saw when it fails. Not for merging.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")

local child = h.new_child()
local N = tonumber(vim.env.PROBE_N or "100")
local out = assert(io.open(vim.env.PROBE_OUT or "probe.txt", "a"))

local function start()
  child.setup()
  child.o.columns, child.o.lines = 200, 50
  child.lua([[
    _G.T = require("duet.terminal")
    _G.text = function(id)
      return h.terminal_text(T.get(id).buf)
    end
    _G.pty_rows = function(job)
      local ok, info = pcall(vim.api.nvim_get_chan_info, job)
      local path = ok and info.pty
      if not path or path == "" then return -1 end
      local flags = vim.uv.constants.O_RDONLY + (vim.uv.constants.O_NOCTTY or 0)
      local fd = vim.uv.fs_open(path, flags, 0)
      if not fd then return -2 end
      local tty = vim.uv.new_tty(fd, false)
      if not tty then vim.uv.fs_close(fd) return -3 end
      local _, rows = tty:get_winsize()
      local reopened = tty:fileno() ~= fd
      tty:close()
      if reopened then vim.uv.fs_close(fd) end
      return rows
    end
    _G.where = function(buf, needle)
      for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if l == needle then return i end
      end
      return 0
    end
    _G.sample = function()
      return {
        t = vim.uv.hrtime() / 1e6,
        pty = pty_rows(s.job),
        srows = s.rows,
        winh = vim.api.nvim_win_get_height(0),
        count = vim.api.nvim_buf_line_count(s.buf),
        top = where(s.buf, "TOP"),
        fin = where(s.buf, "END"),
        got = _G.got[#_G.got],
      }
    end
  ]])
end

local T = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

local function tall_output(rows)
  child.lua(
    [[
    local rows = ...
    local script = "echo TOP; i=1; while [ $i -le 80 ]; do echo line $i; i=$((i+1)); done"
    _G.got = {}
    local function top(lines)
      table.insert(_G.got, #lines)
      return vim.tbl_contains(lines, "TOP") and "TOP" or nil
    end
    h.fake_agent({
      name = "tall",
      cmd = { "sh", "-c", script .. "; echo END; exec cat" },
      is_ready = function(_, lines) return top(lines) ~= nil end,
      read_input = function(_, lines) return top(lines) end,
    })
    require("duet").setup({ agent = "tall" })
    vim.cmd(rows .. "split")
    _G.s = assert(T.Session.new(require("duet.agents").get("tall"), { win = vim.api.nvim_get_current_win() }))
    assert(wait(function() return text(s.id):find("END", 1, true) ~= nil end))
    _G.before = sample()
  ]],
    { rows }
  )
end

local cases = {}
for i = 1, N do
  cases[i] = { i }
end

T["probe"] = MiniTest.new_set({ parametrize = cases })

T["probe"]["tallest window"] = function(i)
  child.o.lines = 120
  tall_output(20)
  child.lua("vim.cmd('tabnew'); vim.api.nvim_win_set_buf(0, s.buf); _G.after_set = sample()")
  local r = child.lua([[
    local samples = {}
    local ok = wait(function()
      local ready = s:is_ready()
      local x = sample()
      x.ready = ready
      if #samples == 0 or samples[#samples].pty ~= x.pty or samples[#samples].count ~= x.count
        or samples[#samples].top ~= x.top or samples[#samples].got ~= x.got then
        samples[#samples + 1] = x
      end
      return ready
    end)
    local res = { ok = ok, before = before, after_set = after_set, samples = samples }
    if not ok then
      res.final = sample()
      local lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)
      local nonblank = {}
      for k, l in ipairs(lines) do
        if vim.trim(l) ~= "" then nonblank[#nonblank + 1] = k end
      end
      res.first_nonblank, res.last_nonblank = nonblank[1], nonblank[#nonblank]
      res.n_nonblank = #nonblank
      res.head = vim.list_slice(lines, 1, 3)
      res.tail = vim.list_slice(lines, #lines - 2, #lines)
      res.mode = vim.api.nvim_get_mode().mode
    end
    return res
  ]])
  out:write(("%d %s %s\n"):format(i, r.ok and "PASS" or "FAIL", vim.json.encode(r)))
  out:flush()
end

return T
