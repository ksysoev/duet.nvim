-- OSC 8 hyperlinks the agent prints, in a child Neovim (links/osc8.lua).
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local lh = dofile("tests/links_helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local child = h.new_child()
local root

local function start()
  root = lh.start(child)
end

local function agent(script, opts)
  lh.agent(child, script, opts)
end

local function rel(name)
  return name:sub(#root + 2)
end

local function require_osc8()
  lh.require_osc8(child)
end

local osc8 = lh.osc8

T["terminal"] = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })

T["terminal"]["attaching OSC 8 tracking twice adds one buffer listener"] = function()
  local count = child.lua([[
    local buf = vim.api.nvim_create_buf(false, true)
    local attach, n = vim.api.nvim_buf_attach, 0
    vim.api.nvim_buf_attach = function(b, ...)
      if b == buf then n = n + 1 end
      return attach(b, ...)
    end
    L.attach_osc8(buf)
    L.attach_osc8(buf)
    vim.api.nvim_buf_attach = attach
    return n
  ]])
  eq(count, 1)
end

T["terminal"]["follows OSC 8 hyperlinks"] = MiniTest.new_set({
  parametrize = { { "file URI" }, { "relative path" } },
})

T["terminal"]["follows OSC 8 hyperlinks"]["with a %s"] = function(kind)
  local target = kind == "file URI" and ("file://" .. root .. "/lua/duet/init.lua#L5") or "lua/duet/init.lua#L5"
  agent(osc8(target, "Open me", "", " now"))
  child.lua("cursor_on('Open me')")
  require_osc8()
  child.type_keys("w", "gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
end

T["terminal"]["ignores an OSC 8 span the program wrote over"] = function()
  local target = "file://" .. root .. "/a.lua"
  agent(
    ("printf '\\033]8;;%s\\033\\\\Open me\\033]8;;\\033\\\\\\n'; sleep 0.2; printf '\\033[1A\\rOther b.lua\\n'"):format(
      target
    )
  )
  child.lua("cursor_on('Other')")
  child.type_keys("gf")
  -- The cursor is on "Other", where the stale link was: nothing opens.
  eq(child.lua_get("where().terminal"), true)
  child.lua("cursor_on('b.lua')")
  child.type_keys("gf")
  eq(rel(child.lua_get("where().name")), "b.lua")
end

T["terminal"]["places OSC 8 hyperlinks after multibyte text"] = MiniTest.new_set({
  parametrize = { { "⏺ " }, { "漢字 " } },
})

T["terminal"]["places OSC 8 hyperlinks after multibyte text"]["after %s"] = function(prefix)
  agent(osc8("file://" .. root .. "/lua/duet/init.lua#L5", "link", prefix, " end"))
  -- The last letter: a span placed by screen cells as bytes ends before it.
  child.lua("cursor_on('k end')")
  require_osc8()
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
  -- The space before the link is not part of it; such a span starts before it.
  child.lua("vim.cmd.wincmd('p'); cursor_on(' link')")
  child.type_keys("gf")
  eq(child.lua_get("where().terminal"), true)
end

T["terminal"]["keeps OSC 8 hyperlinks on their line while the scrollback is trimmed"] = function()
  -- The agent waits so the test can shrink the scrollback first; then output arrives in
  -- pieces, so lines are dropped from the top while the link's text is not in yet.
  local print_link = osc8("file://" .. root .. "/lua/duet/init.lua#L5", "LINK")
  agent(
    "sleep 0.3; for i in $(seq 1 60); do echo filler$i; done; "
      .. print_link
      .. "; for i in 1 2 3 4 5 6 7 8; do sleep 0.01; echo after$i; done"
  )
  child.lua("vim.bo[s.buf].scrollback = 3")
  child.lua("cursor_on('after8'); cursor_on('LINK')")
  require_osc8()
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
end

T["terminal"]["records OSC 8 hyperlinks at the bottom of the output"] = MiniTest.new_set({
  parametrize = {
    -- The link is on the last screen row and the screen scrolls, in pieces, before
    -- duet reads the link's text.
    {
      "while the screen scrolls",
      "for i in $(seq 1 60); do echo f$i; done; %s; "
        .. "for i in 1 2 3 4 5 6 7 8 9 10; do sleep 0.004; echo after$i; done",
    },
    { "after a long output", "for i in $(seq 1 200); do echo f$i; done; %s" },
  },
})

T["terminal"]["records OSC 8 hyperlinks at the bottom of the output"]["%s"] = function(_, script)
  agent(script:format(osc8("file://" .. root .. "/lua/duet/init.lua#L5", "LINK")))
  child.lua("cursor_on('LINK')")
  require_osc8()
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
end

T["terminal"]["keeps at most 500 OSC 8 hyperlinks"] = function()
  agent([[for i in $(seq 1 600); do printf '\033]8;;file:///x%d\033\\L\033]8;;\033\\\n' $i; done]])
  child.lua("cursor_on('L')")
  require_osc8()
  local count = child.lua_get([[(function()
    local ns = vim.api.nvim_create_namespace("duet.links.osc8")
    local function spans()
      return #vim.api.nvim_buf_get_extmarks(s.buf, ns, 0, -1, {})
    end
    -- All 600 lines are out and the cap is reached; then the links still coming in
    -- must not take the count past it.
    assert(wait(function()
      return vim.api.nvim_buf_line_count(s.buf) >= 600 and spans() >= 500
    end), "fewer than 500 spans")
    h.settle(300)
    return spans()
  end)()]])
  eq(count, 500)
end

T["terminal"]["follows an OSC 8 link printed over the previous frame"] = function()
  -- A TUI such as Claude Code redraws rows in place: when TermRequest comes, the row may
  -- still hold the previous frame's text, which is not the link's.
  local target = "file://" .. root .. "/lua/duet/init.lua#L5"
  agent("printf 'x OLDOLDOLD\\n'; sleep 0.2; printf '\\033[1A\\r'; " .. osc8(target, "LINK", "x ", "      "))
  child.lua("cursor_on('LINK')")
  require_osc8()
  child.type_keys("gf")
  local at = child.lua_get("where()")
  eq({ rel(at.name), at.line }, { "lua/duet/init.lua", 5 })
end

T["terminal"]["ignores text written over an OSC 8 link right after it"] = function()
  -- The row is rewritten while the fallback delay, made longer than any wait of the case,
  -- still runs: the link's text can only come from the first write of its line after
  -- TermRequest. The agent goes on each time the test sends a line to its input (not echoed:
  -- `stty -echo`). Neovim may write the link's line before TermRequest, so once the span is
  -- there the agent prints the row again (the same link text, a changed row), and the test
  -- waits for the span to take its text before the agent writes over it.
  child.lua("require('duet.links.osc8').write_wait_ms = 10 * h.timeout()")
  local target = "file://" .. root .. "/a.lua"
  agent(
    "stty -echo; "
      .. osc8(target, "LINK", "x ")
      .. "; read _; printf '\\033[1A\\rx LINK.\\n'; read _; printf '\\033[1A\\rx OTHER text\\n'"
  )
  eq(child.lua_get("h.wait_for_text(s.buf, 'x LINK')"), true)
  require_osc8()
  child.lua("vim.api.nvim_chan_send(s.job, '\\r')")
  local settled = child.lua_get([[h.wait(function()
    local ns = vim.api.nvim_create_namespace("duet.links.osc8")
    local marks = vim.api.nvim_buf_get_extmarks(s.buf, ns, 0, -1, { details = true })
    return #marks == 1 and marks[1][4].end_col ~= nil
  end)]])
  eq(settled, true)
  child.lua("vim.api.nvim_chan_send(s.job, '\\r')")
  child.lua("cursor_on('OTHER')")
  child.type_keys("gf")
  eq(child.lua_get("where().terminal"), true)
end

return T
