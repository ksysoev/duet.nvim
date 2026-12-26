local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local P = "\27[200~"
local E = "\27[201~"

-- Pure functions ---------------------------------------------------------------

local T = MiniTest.new_set()

T["sanitize()"] = MiniTest.new_set({
  parametrize = {
    { "plain text", "hello world", "hello world" },
    { "keeps newlines and tabs", "a\n\tb\n", "a\n\tb\n" },
    { "CRLF to LF", "a\r\nb\r\n", "a\nb\n" },
    { "lone CR to LF", "a\rb", "a\nb" },
    { "removes NUL, BEL, backspace, DEL", "a\0b\7c\8d\127e", "abcde" },
    { "removes vertical tab, form feed, ^C, ^D, ^Z", "a\11\12\3\4\26b", "ab" },
    { "neutralises an early paste end", "x" .. E .. "\rrm -rf\r", "x[201~\nrm -rf\n" },
    { "removes ESC sequences' ESC", "\27[31mred\27[0m", "[31mred[0m" },
    { "removes C1 controls", "a\194\155b\194\128c\194\159d", "abcd" },
    { "keeps U+00A0 and later", "\194\160\194\169", "\194\160\194\169" },
    { "keeps multibyte text", "é Ж 🙂 漢字 ‘›’", "é Ж 🙂 漢字 ‘›’" },
    { "empty", "", "" },
  },
})

T["sanitize()"]["works"] = function(_, input, want)
  eq(require("duet.send").sanitize(input), want)
end

T["payload()"] = function()
  eq(require("duet.send").payload("a\nb"), P .. "a\nb" .. E)
end

T["writes()"] = MiniTest.new_set()

T["writes()"]["writes a short paste at once"] = function()
  eq(require("duet.send").writes("a\nb"), { P .. "a\nb" .. E })
end

T["writes()"]["writes a paste of exactly a chunk at once"] = function()
  local text = string.rep("x", 4096 - #P - #E)
  eq(require("duet.send").writes(text), { P .. text .. E })
end

T["writes()"]["puts the markers on their own in a longer paste"] = function()
  local text = string.rep("x", 4096 - #P - #E + 1)
  eq(require("duet.send").writes(text), { P, text, E })
end

T["writes()"]["never splits the end marker at a chunk boundary"] = function()
  -- In one payload, this length put the end marker's ESC at byte 4096.
  local text = string.rep("x", 4096 - #P - 1)
  eq(require("duet.send").writes(text), { P, text, E })
  eq(require("duet.send").writes(string.rep("y", 4097)), { P, string.rep("y", 4096), "y", E })
end

T["chunks()"] = MiniTest.new_set({
  parametrize = {
    { "empty", "", 4, {} },
    { "shorter than size", "abc", 4, { "abc" } },
    { "exactly size", "abcd", 4, { "abcd" } },
    { "splits", "abcdefghij", 4, { "abcd", "efgh", "ij" } },
    { "keeps a 2-byte character whole", "abcé", 4, { "abc", "é" } },
    { "keeps a 4-byte character whole", "ab🙂cd", 4, { "ab", "🙂", "cd" } },
    { "character longer than size", "🙂", 2, { "\240\159", "\153\130" } },
    { "size 1", "ab", 1, { "a", "b" } },
  },
})

T["chunks()"]["works"] = function(_, data, size, want)
  eq(require("duet.send").chunks(data, size), want)
end

T["probe()"] = MiniTest.new_set({
  parametrize = {
    { "a slash command", "/copy", "/copy" },
    { "without whitespace", "fix  the\tbug ", "fixthebug" },
    { "shell mode", "!echo duet-ok", "!echoduet-ok" },
    { "several lines", "one\ntwo", vim.NIL },
    { "only no-break spaces", "\194\160\194\160", vim.NIL },
    { "a long text", string.rep("word ", 41), vim.NIL },
    { "150 bytes, the longest probed", string.rep("x", 150), string.rep("x", 150) },
    { "151 bytes, which opencode may summarise", string.rep("x", 151), vim.NIL },
  },
})

T["probe()"]["works"] = function(_, text, want)
  local got = require("duet.send").probe(text)
  eq(got == nil and vim.NIL or got, want)
end

T["compact()"] = MiniTest.new_set({
  parametrize = {
    {
      "a wrapped, indented box",
      "❯ see https://example.com/a/\n  long/path",
      "❯seehttps://example.com/a/long/path",
    },
    { "a no-break space", "!\194\160ls", "!ls" },
    { "keeps other characters", "é\194\169", "é\194\169" },
  },
})

T["compact()"]["works"] = function(_, text, want)
  eq(require("duet.send").compact(text), want)
end

T["chunks()"]["joins back to the input"] = function()
  local send = require("duet.send")
  local parts = {}
  for i = 1, 500 do
    parts[i] = ("%d: aé🙂漢\n"):format(i)
  end
  local data = table.concat(parts)
  for _, size in ipairs({ 3, 4, 7, 64, 4096 }) do
    local chunks = send.chunks(data, size)
    eq(table.concat(chunks), data)
    for _, chunk in ipairs(chunks) do
      eq(#chunk <= size, true)
    end
  end
end

-- The input box decisions (duet.send.box). Each case is { name, { inputs…, want } }: a
-- table, so a nil input (no box on screen, no probe) is a missing field.

T["box.paste_shown()"] = MiniTest.new_set({
  parametrize = {
    { "no box on screen (a dialog replaced it)", { before = "> ", probe = "x", want = false } },
    { "empty box, unchanged", { box = "> ", before = "> ", probe = "x", want = false } },
    { "empty box before, the text now", { box = "> x", before = "> ", probe = "x", want = true } },
    { "a redraw with other text", { box = '> Try "something"', before = "> ", probe = "/copy", want = false } },
    {
      "a placeholder that shares a word",
      { box = '> Try "write a test for it" ', before = '> Try "write a test for it"', probe = "test", want = false },
    },
    { "a paste summary, no probe", { box = "> [Pasted text #1 +2 lines]", before = "> ", want = true } },
    { "text longer than the box: part of it, no probe", { box = "> [Pas", before = "> ", want = true } },
    {
      "a wrapped, indented box",
      { box = "> see https://a/\n  b", before = "> ", probe = "seehttps://a/b", want = true },
    },
    { "no box before, the text now", { box = "> x", probe = "x", want = true } },
  },
})

T["box.paste_shown()"]["works"] = function(_, c)
  eq(require("duet.send.box").paste_shown(c.box, c.before, c.probe), c.want)
end

T["box.paste_check()"] = MiniTest.new_set({
  parametrize = {
    { "a dialog replacing the box", { ready = false, reading = true, before = "> ", probe = "x", want = false } },
    { "a dialog, no input reading", { ready = false, reading = false, want = false } },
    { "no input reading: the timed fallback", { ready = true, reading = false, want = true } },
    { "the paste shown", { ready = true, reading = true, box = "> x", before = "> ", probe = "x", want = true } },
    { "box unchanged", { ready = true, reading = true, box = "> ", before = "> ", probe = "x", want = false } },
    { "ready, box off screen", { ready = true, reading = true, before = "> ", probe = "x", want = false } },
  },
})

T["box.paste_check()"]["works"] = function(_, c)
  eq(require("duet.send.box").paste_check(c.ready, c.reading, c.box, c.before, c.probe), c.want)
end

T["box.enter_taken()"] = MiniTest.new_set({
  parametrize = {
    {
      "box off screen (a redraw, or a dialog replaced it)",
      { at = { before = "> ", shown = "> x", probe = "x" }, want = false },
    },
    { "box unchanged since Enter", { box = "> x", at = { before = "> ", shown = "> x", probe = "x" }, want = false } },
    { "back to the empty box", { box = "> ", at = { before = "> ", shown = "> x", probe = "x" }, want = true } },
    { "still shows the text", { box = "> x ", at = { before = "> ", shown = "> x", probe = "x" }, want = false } },
    {
      "a new placeholder that holds the text",
      { box = '> Try "why is y set?"', at = { before = "> ", shown = "> y", probe = "y" }, want = true },
    },
    {
      "a summary drawn late, no probe",
      { box = "> [Pasted text #1 +2 lines]", at = { before = "> ", shown = "> [Pas" }, want = false },
    },
    { "text longer than the box: shrunk, no probe", { box = "> [P", at = { shown = "> [Pas" }, want = true } },
    { "nothing shown at Enter, no probe", { box = "> a", at = { before = "> " }, want = false } },
  },
})

T["box.enter_taken()"]["works"] = function(_, c)
  eq(require("duet.send.box").enter_taken(c.box, c.at), c.want)
end

T["box.after_enter()"] = MiniTest.new_set({
  parametrize = {
    { "no input reading: the timed fallback", false, false, "done" },
    { "the paste never showed: wait the settle time", true, false, "wait" },
    { "the paste showed: poll the box", true, true, "poll" },
  },
})

T["box.after_enter()"]["works"] = function(_, reading, seen, want)
  eq(require("duet.send.box").after_enter(reading, seen), want)
end

T["box.holds_text()"] = MiniTest.new_set({
  parametrize = {
    { "no box (can't read it)", { want = false } },
    { "an empty box", { box = "", want = false } },
    { "blank rows", { box = "\n  \n", want = false } },
    { "a no-break space", { box = "\194\160", want = false } },
    { "typed text", { box = "draft", want = true } },
    { "a shell mode's bang", { box = "!", want = true } },
    { "text on a later row", { box = "\nx", want = true } },
  },
})

T["box.holds_text()"]["works"] = function(_, c)
  eq(require("duet.send.box").holds_text(c.box), c.want)
end

local LONG = string.rep("abcdefghij", 7)

T["box.holds_text_reason()"] = MiniTest.new_set({
  parametrize = {
    { "a line", { box = "draft", want = 'its input box holds text: "draft"' } },
    {
      "lines, on one line",
      { box = "fix the\ntests\r\nnow", want = 'its input box holds text: "fix the⏎tests⏎now"' },
    },
    { "blank rows around it", { box = "\n  draft  \n", want = 'its input box holds text: "draft"' } },
    {
      "a long text, cut",
      { box = LONG, want = ('its input box holds text: "%s…"'):format(LONG:sub(1, 59)) },
    },
  },
})

T["box.holds_text_reason()"]["works"] = function(_, c)
  eq(require("duet.send.box").holds_text_reason(c.box), c.want)
end

-- With a fake agent -------------------------------------------------------------

local child = h.new_child()
local out

-- The fake agent puts its tty in raw mode first, so the bytes duet writes reach it
-- unchanged (no echo, no CR to LF, no line length limit), then prints READY.
local AGENT = [[stty raw -echo; printf 'READY\r\n'; exec cat > "$OUT"]]

local function start()
  out = h.tmp_dir() .. "/out"
  child.setup()
  child.o.columns, child.o.lines = 200, 50
  child.lua(
    [[
    _G.out = ...
    -- The adapter's read_screen, from _G.ready and (once set) _G.read_box: the box's `>` prompt
    -- (and a space after it) dropped, as an adapter gives the typed text ("" when empty).
    _G.screen_methods = function()
      return {
        read_screen = function(self, lines)
          local box = _G.read_box and _G.read_box(self, lines)
          return { ready = _G.ready(self, lines), input = box and (box:gsub("^> ?", "")) }
        end,
      }
    end
    P, E = "\27[200~", "\27[201~"
    _G.writes = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      table.insert(_G.writes, data)
      return chan_send(chan, data)
    end
    -- Set _G.dialog to make the agent "ask something": not ready, whatever its output.
    _G.dialog = false
    _G.ready = function(_, lines)
      if _G.dialog then
        return false
      end
      for _, line in ipairs(lines) do
        if line:find("READY", 1, true) then
          return true
        end
      end
      return false
    end
    -- Register a fake agent running `script` with $OUT set, and make it the default.
    _G.fake = function(script, opts)
      h.fake_agent(vim.tbl_extend("error", {
        script = script,
        env = { OUT = _G.out },
      }, _G.screen_methods()))
      require("duet").setup(vim.tbl_deep_extend("force", { agent = "fake", send = { submit_delay_ms = 20 } }, opts or {}))
    end
    _G.read = function(path)
      local f = io.open(path, "rb")
      if not f then
        return nil
      end
      local data = f:read("*a")
      f:close()
      return data
    end
    _G.wait_out = function(want, ms)
      vim.wait(h.timeout(ms or 5000), function()
        return _G.read(_G.out) == want
      end, 10)
      return _G.read(_G.out)
    end
    -- Send and record what on_done got, in _G.done (the error) and _G.infos (the info, or
    -- "none").
    _G.done, _G.infos = {}, {}
    _G.send = function(text, opts)
      opts = opts or {}
      opts.on_done = function(err, info)
        table.insert(_G.done, err or "ok")
        table.insert(_G.infos, info or "none")
      end
      return require("duet").send(text, opts)
    end
    _G.wait_done = function(n, ms)
      vim.wait(h.timeout(ms or 5000), function()
        return #_G.done >= n
      end, 10)
      return _G.done
    end
  ]],
    { out }
  )
end

local function fake(script, opts)
  child.lua("_G.fake(...)", { script or AGENT, opts or {} })
end

local function wait_out(want, ms)
  return child.lua_get("_G.wait_out(...)", { want, ms })
end

local S = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })
T["send()"] = S

S["writes the paste and the submit"] = function()
  fake()
  eq(child.lua_get("_G.send('first line\\nsecond line')"), true)
  eq(wait_out(P .. "first line\nsecond line" .. E .. "\r"), P .. "first line\nsecond line" .. E .. "\r")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
end

S["pastes without submitting"] = function()
  fake()
  child.lua("_G.send('draft', { submit = false })")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(wait_out(P .. "draft" .. E), P .. "draft" .. E)
end

S["sanitizes the text"] = function()
  fake()
  child.lua("_G.send(...)", { "a\r\nb" .. E .. "\rc\3" })
  eq(wait_out(P .. "a\nb[201~\nc" .. E .. "\r"), P .. "a\nb[201~\nc" .. E .. "\r")
end

S["keeps sends in order"] = function()
  fake()
  child.lua([[
    _G.send("one")
    _G.send("two", { submit = false })
    _G.send("three")
  ]])
  local want = P .. "one" .. E .. "\r" .. P .. "two" .. E .. P .. "three" .. E .. "\r"
  eq(wait_out(want), want)
  eq(child.lua_get("_G.wait_done(3)"), { "ok", "ok", "ok" })
end

S["shows the bytes in a cat -v terminal"] = function()
  fake([[stty raw -echo; printf 'READY\r\n'; exec cat -v]])
  child.lua("_G.send('hi')")
  local want = "^[[200~hi^[[201~^M"
  eq(
    child.lua(
      [[local want = ...
      return vim.wait(h.timeout(5000), function()
        local s = require("duet.terminal").list()[1]
        return table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), "\n"):find(want, 1, true) ~= nil
      end, 10)]],
      { want }
    ),
    true
  )
end

S["sends 100 KB in order, in chunks"] = function()
  fake()
  -- Start the agent first, so the big send is written at once.
  child.lua("_G.send('warm-up', { submit = false })")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua([[
    _G.writes, _G.done = {}, {}
    local lines, size, i = {}, 0, 0
    while size < 100 * 1024 do
      i = i + 1
      lines[i] = ("line %05d: äöü — 🙂 漢字\n"):format(i)
      size = size + #lines[i]
    end
    _G.big = table.concat(lines)
    _G.send(_G.big)
    _G.writes_at_return = #_G.writes
  ]])
  child.lua("_G.want = P .. 'warm-up' .. E .. require('duet.send').payload(_G.big) .. '\\r'")
  local want_len = child.lua_get("#_G.want")
  eq(#wait_out(child.lua_get("_G.want"), 10000), want_len)
  eq(child.lua_get("_G.read(_G.out) == _G.want"), true)
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  local writes = child.lua_get("vim.tbl_map(function(w) return #w end, _G.writes)")
  eq(#writes > 25, true)
  for _, n in ipairs(writes) do
    eq(n <= 4096, true)
  end
  -- send() returned after the first write: the rest went out on later loop turns.
  -- send() returned before writing anything: the writes went out on later loop turns.
  eq(child.lua_get("_G.writes_at_return"), 0)
  -- The markers went on their own; the last write is the submit.
  eq(child.lua_get("{ _G.writes[1], _G.writes[#_G.writes - 1], _G.writes[#_G.writes] }"), { P, E, "\r" })
end

S["starts the agent and waits until it is ready"] = function()
  fake([[stty raw -echo; sleep 0.4; printf 'READY\r\n'; exec cat > "$OUT"]])
  local win = child.api.nvim_get_current_win()
  eq(child.lua_get("_G.send('hello')"), true)
  eq(child.lua_get("#require('duet.terminal').list()"), 1)
  eq(child.lua_get("require('duet.terminal').list()[1]:is_visible()"), true)
  eq(child.api.nvim_get_current_win(), win)
  eq(child.lua_get("#_G.writes"), 0)
  eq(wait_out(P .. "hello" .. E .. "\r"), P .. "hello" .. E .. "\r")
  eq(child.lua_get("require('duet.terminal').list()[1]:is_ready()"), true)
end

-- #631: without read_screen, only the start-up waits (for output, then quiet).
S["waits only for the start-up of an agent without read_screen"] = function()
  fake([[sleep 0.4; printf 'UP\r\n'; sleep 5]])
  child.lua([[
    local base = require("duet.agents").get("fake")
    h.fake_agent({ cmd = base.cmd, capabilities = base.capabilities, launch = base.launch })
  ]])
  child.lua("_G.send('one')")
  -- Nothing before the agent has drawn its output and gone quiet.
  child.lua([[
    local buf = require("duet.terminal").list()[1].buf
    assert(wait(function()
      return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false)):find("UP", 1, true) ~= nil
    end))
  ]])
  eq(child.lua_get("#_G.writes"), 0)
  child.lua("vim.wait(h.timeout(2000), function() return #_G.writes >= 1 end, 5)")
  eq(child.lua_get("_G.writes[1]"), P .. "one" .. E)
  -- Once seen ready, a send goes out at once.
  child.lua("_G.wait_done(1); _G.writes = {}; _G.send('two')")
  child.lua("vim.wait(h.timeout(1000), function() return #_G.writes >= 1 end, 5)")
  eq(child.lua_get("_G.writes[1]"), P .. "two" .. E)
end

S["does not show a hidden agent without read_screen while it starts up"] = function()
  fake([[sleep 0.4; printf 'UP\r\n'; sleep 5]])
  child.lua([[
    local base = require("duet.agents").get("fake")
    h.fake_agent({ cmd = base.cmd, capabilities = base.capabilities, launch = base.launch })
    _G.hidden = assert(require("duet.terminal").ensure(nil, { show = false }))
  ]])
  child.lua("_G.send('one')")
  child.lua("vim.wait(h.timeout(2000), function() return #_G.writes >= 1 end, 5)")
  eq(child.lua_get("{ _G.writes[1], _G.hidden:is_visible() }"), { P .. "one" .. E, false })
end

S["waits while the agent is asking something"] = function()
  fake()
  child.lua("_G.send('one')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua("_G.dialog = true; assert(h.next_ms()); _G.writes = {}; _G.send('two'); h.settle(300)")
  eq(child.lua_get("#_G.writes"), 0)
  child.lua("_G.dialog = false")
  local want = P .. "one" .. E .. "\r" .. P .. "two" .. E .. "\r"
  eq(wait_out(want), want)
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
end

S["fails when the agent keeps asking"] = function()
  fake(nil, { send = { ready_timeout_ms = 200 } })
  child.lua("_G.send('one')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua("_G.dialog = true; assert(h.next_ms()); _G.writes = {}; _G.send('two')")
  local done = child.lua_get("_G.wait_done(2)")
  eq(done[2]:find("fake is not ready for input after 200 ms", 1, true) ~= nil, true)
  -- Nothing was pasted.
  eq(child.lua_get("_G.infos[2]"), "none")
  eq(child.lua_get("#_G.writes"), 0)
end

S["pastes without submitting when a dialog opens before Enter"] = function()
  fake(nil, { send = { submit_delay_ms = 100 } })
  child.lua([[
    _G.send("x")
    _G.send("y")
    -- Open the dialog once the paste is written, during the submit delay, with the
    -- terminal hidden.
    assert(vim.wait(h.timeout(3000), function() return vim.endswith(_G.writes[#_G.writes] or "", E) end, 5), "the paste was not written")
    _G.dialog = true
    require("duet.terminal").list()[1]:hide()
  ]])
  -- "y" is dropped: pasted after "x", it would be submitted together with it.
  local msg = "send: fake is asking something: the text was pasted but not submitted"
  eq(child.lua_get("_G.wait_done(2)"), { msg, msg })
  -- No info: the adapter can't read the box, so whether "x" is in it is not known; "y" was
  -- never pasted.
  eq(child.lua_get("_G.infos"), { "none", "none" })
  child.lua("_G.dialog = false; h.settle(300)")
  eq(child.lua_get("_G.read(_G.out)"), P .. "x" .. E)
  -- The terminal is shown, so the user sees the dialog and the text left in the input.
  eq(child.lua_get("require('duet.terminal').list()[1]:is_visible()"), true)
end

S["submits when the agent looks busy only for a moment before Enter"] = function()
  fake(nil, { send = { submit_delay_ms = 50 } })
  child.lua([[
    _G.send("x")
    assert(vim.wait(h.timeout(3000), function() return vim.endswith(_G.writes[#_G.writes] or "", E) end, 5), "the paste was not written")
    -- A redraw: the input box is off screen for less than the grace period.
    _G.dialog = true
    vim.defer_fn(function() _G.dialog = false end, 200)
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(wait_out(P .. "x" .. E .. "\r"), P .. "x" .. E .. "\r")
end

S["submits a slash command while Claude Code's command menu is open"] = function()
  -- Claude Code's screens and readiness rule: the input box, then (once the paste has
  -- arrived) a cleared screen with the box holding `/clear` and the command menu below
  -- it. The test checks that Enter went through on the menu's screen: from the paste until
  -- the menu shows, the agent reads as not ready, which holds Enter back.
  local rule = string.rep("─", 60)
  local box = ("printf '%%s\\r\\n' '%s' '❯ ' '%s'"):format(rule, rule)
  local menu = ("printf '\\033[2J\\033[H'; printf '%%s\\r\\n' '%s' '❯\194\160/clear' '%s' '  ❯ /clear    Start a new session'"):format(
    rule,
    rule
  )
  local paste = #(P .. "/clear" .. E)
  fake(
    ([[stty raw -echo; %s; dd bs=1 count=%d of="$OUT" 2>/dev/null; %s; exec cat >> "$OUT"]]):format(box, paste, menu)
  )
  child.lua([[
    local claude = require("duet.agents").get("claude")
    -- Whether the last check (the one before Enter) saw the menu.
    _G.saw_menu = false
    _G.ready = function(_, lines)
      _G.saw_menu = table.concat(lines, "\n"):find("❯ /clear    Start", 1, true) ~= nil
      if #_G.writes > 0 and not _G.saw_menu then
        return false
      end
      return claude:read_screen(lines).ready
    end
  ]])
  child.lua("_G.send('/clear', { timings = { grace_ms = h.timeout(5000) } })")
  -- Longer than the grace period, so a menu that never shows fails with send()'s error.
  eq(child.lua_get("_G.wait_done(1, 10000)"), { "ok" })
  eq(wait_out(P .. "/clear" .. E .. "\r"), P .. "/clear" .. E .. "\r")
  eq(child.lua_get("_G.saw_menu"), true)
end

-- Give the fake agent an input box: the last line that starts with ">".
-- Each write records what that box showed when it was written, in _G.seen.
local function with_box_reader()
  child.lua([[
    local base = require("duet.agents").get("fake")
    _G.read_box = function(_, lines)
      for i = #lines, 1, -1 do
        if vim.startswith(lines[i], ">") then
          return lines[i]
        end
      end
      return nil
    end
    h.fake_agent(vim.tbl_extend("error", {
      cmd = base.cmd,
      capabilities = base.capabilities,
      launch = base.launch,
    }, _G.screen_methods()))
    _G.seen = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      local s = require("duet.terminal").list()[1]
      table.insert(_G.seen, { data, s and s:input() or vim.NIL })
      return chan_send(chan, data)
    end
  ]])
end

S["waits for the agent to show the paste and take Enter in"] = function()
  -- An agent slow to draw, as Claude Code is while it starts: it shows each paste in its
  -- input box (the last ">" line) 0.4 s after reading it, and clears the box 0.4 s after
  -- reading Enter.
  local paste = #(P .. "/copy" .. E)
  local step = (
    [[dd bs=1 count=%d >> "$OUT" 2>/dev/null; sleep 0.4; printf '> /copy\r\n'; ]]
    .. [[dd bs=1 count=1 >> "$OUT" 2>/dev/null; sleep 0.4; printf '>\r\n']]
  ):format(paste)
  fake(([[stty raw -echo; printf 'READY\r\n>\r\n'; %s; %s; exec cat >> "$OUT"]]):format(step, step))
  with_box_reader()
  child.lua("_G.send('/copy'); _G.send('/copy')")
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  local want = P .. "/copy" .. E .. "\r" .. P .. "/copy" .. E .. "\r"
  eq(wait_out(want), want)
  -- Enter went in once the paste showed, and the next paste once the box was cleared.
  eq(child.lua_get("_G.seen"), {
    { P .. "/copy" .. E, "" },
    { "\r", "/copy" },
    { P .. "/copy" .. E, "" },
    { "\r", "/copy" },
  })
end

S["presses Enter anyway when the paste never shows"] = function()
  fake()
  with_box_reader()
  child.lua([[
    _G.read_box = function() return "> " end
    _G.send("x", { timings = { grace_ms = 200 } })
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(wait_out(P .. "x" .. E .. "\r"), P .. "x" .. E .. "\r")
end

S["tells the text is pasted when the box shows it with the dialog open"] = function()
  fake(nil, { send = { submit_delay_ms = 100 } })
  with_box_reader()
  child.lua([[
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      -- A dialog opens as the paste goes in, and the box still shows the paste.
      _G.box = "> " .. data:gsub("\27%[20[01]~", "")
      _G.dialog = true
    end
    _G.send("x")
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "send: fake is asking something: the text was pasted but not submitted" })
  eq(child.lua_get("_G.infos"), { { pasted = true } })
end

S["gives no info when the box does not show the text with the dialog open"] = function()
  fake(nil, { send = { submit_delay_ms = 100 } })
  with_box_reader()
  child.lua([[
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      -- A dialog opens before the box shows the paste.
      _G.dialog = true
    end
    _G.send("x")
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "send: fake is asking something: the text was pasted but not submitted" })
  eq(child.lua_get("_G.infos"), { "none" })
end

S["goes on when the input does not change after Enter"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The box shows each paste, and keeps it after Enter.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    _G.at = {}
    vim.api.nvim_chan_send = function(chan, data)
      table.insert(_G.at, vim.uv.now())
      if data ~= "\r" then
        _G.box = "> " .. data
      end
      return chan_send(chan, data)
    end
    _G.send("one", { timings = { settle_ms = 300 } })
    -- Without submit: a submitting send would wait for the box, which keeps "one", to be empty.
    _G.send("two", { submit = false })
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  local want = P .. "one" .. E .. "\r" .. P .. "two" .. E
  eq(wait_out(want), want)
  -- The second paste waited for the settle time after the first Enter.
  eq(child.lua_get("_G.at[3] - _G.at[2] >= 300"), true)
end

S["fails the next submitting send when the input stays in the box after Enter"] = function()
  fake(nil, { send = { ready_timeout_ms = 300 } })
  with_box_reader()
  child.lua([[
    -- The agent didn't take Enter in (a menu took it, say): the box keeps duet's own text.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      if data ~= "\r" then
        _G.box = "> " .. data:gsub("\27%[20[01]~", "")
      end
      return chan_send(chan, data)
    end
    _G.send("one", { timings = { settle_ms = 100 } })
    _G.send("two")
    _G.send("three")
  ]])
  local done = child.lua_get("_G.wait_done(3)")
  eq(done[1], "ok")
  eq(done[2]:find('its input box holds text: "one" (clear or submit it', 1, true) ~= nil, true)
  -- The send queued after it is dropped, with the same error; nothing more was written.
  eq(done[3], done[2])
  local want = P .. "one" .. E .. "\r"
  eq(wait_out(want), want)
end

S["does not take a redraw for the paste"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- Once the paste is written, the box first redraws with other text, then shows the
    -- paste 300 ms later.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      -- Written (and recorded in _G.seen) before the box changes.
      chan_send(chan, data)
      if data == "\r" then
        _G.box = "> "
      else
        _G.box = '> Try "something"'
        vim.defer_fn(function() _G.box = "> /copy" end, 300)
      end
    end
    _G.send("/copy")
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(child.lua_get("_G.seen[2]"), { "\r", "/copy" })
end

S["does not take a placeholder that shares a word for the paste"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The empty box redraws with a placeholder the adapter doesn't know (which holds the text,
    -- "test") at once, and shows the paste 300 ms later. After Enter, it goes back to empty.
    local placeholder = '> Try "write a test for it"'
    _G.box = "> "
    _G.read_box = function() return _G.box end
    _G.at = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      table.insert(_G.at, vim.uv.now())
      if data == "\r" then
        vim.defer_fn(function() _G.box = "> " end, 100)
      else
        _G.box = placeholder .. " "
        vim.defer_fn(function() _G.box = "> test" end, 300)
      end
    end
    _G.send("test")
    _G.send("test")
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  eq(child.lua_get("{ _G.seen[2][2], _G.seen[4][2] }"), { "test", "test" })
  -- The box went back to empty: no need to wait out the settle time.
  eq(child.lua_get("_G.at[3] - _G.at[2] < 1000"), true)
end

S["takes a new placeholder that holds the text for Enter taken in"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The box shows the paste at once; Enter clears it to a placeholder that holds "y".
    _G.box = "> "
    _G.read_box = function() return _G.box end
    _G.at = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      table.insert(_G.at, vim.uv.now())
      _G.box = data == "\r" and '> Try "why is y set?"' or "> y"
    end
    _G.send("y", { timings = { settle_ms = 3000 } })
    -- Without submit: a placeholder the adapter doesn't know reads as text, which a submitting
    -- send waits for the user to clear.
    _G.send("y", { submit = false })
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  eq(child.lua_get("_G.at[3] - _G.at[2] < 1000"), true)
end

S["waits for a long text's box to shrink after Enter"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- A two-line text: the box first shows part of it, Enter goes in, then the box shows
    -- a summary (longer: not Enter taken in), and is cleared 300 ms later.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    _G.at = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      table.insert(_G.at, vim.uv.now())
      if data == "\r" then
        vim.defer_fn(function() _G.box = "> [Pasted text #1 +2 lines]" end, 50)
        vim.defer_fn(function() _G.box = "> " end, 300)
      else
        _G.box = "> [Pas"
      end
    end
    _G.send("one\ntwo")
    _G.send("three\nfour")
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  eq(child.lua_get("_G.at[3] - _G.at[2] >= 300"), true)
end

S["waits the whole settle time when the paste showed late"] = function()
  fake()
  with_box_reader()
  child.lua([[
    local timings = { grace_ms = 200, settle_ms = 600 }
    -- The box shows each paste 400 ms after it is written (after the grace time), and
    -- never clears it.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    _G.at = {}
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      table.insert(_G.at, vim.uv.now())
      if data ~= "\r" then
        vim.defer_fn(function() _G.box = "> " .. data end, 400)
      end
      return chan_send(chan, data)
    end
    _G.send("one", { timings = timings })
    -- Without submit: a submitting send would wait for the box, which keeps "one", to be empty.
    _G.send("two", { submit = false })
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  eq(child.lua_get("_G.at[3] - _G.at[2] >= 600"), true)
end

S["waits for a box that holds text to be empty before a submitting send"] = function()
  fake(nil, { send = { ready_timeout_ms = 5000 } })
  with_box_reader()
  child.lua([[
    -- The user's draft stays in the box for 400 ms, then they clear it.
    _G.box = "> draft"
    _G.read_box = function() return _G.box end
    _G.t0 = vim.uv.now()
    vim.defer_fn(function()
      _G.cleared_at = vim.uv.now()
      _G.box = "> "
    end, 400)
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      _G.box = data == "\r" and "> " or "> x"
    end
    _G.send("x")
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  -- Nothing went in while the box held the draft.
  eq(child.lua_get("_G.seen[1]"), { P .. "x" .. E, "" })
  eq(child.lua_get("_G.cleared_at ~= nil"), true)
  eq(wait_out(P .. "x" .. E .. "\r"), P .. "x" .. E .. "\r")
end

S["fails a submitting send, and drops the queue, when the box still holds text"] = function()
  fake(nil, { send = { ready_timeout_ms = 300 } })
  with_box_reader()
  child.lua([[
    _G.read_box = function() return "> draft" end
    _G.send("x")
    _G.send("y")
  ]])
  local done = child.lua_get("_G.wait_done(2)")
  eq(#done, 2)
  -- It quotes the text in the way.
  local want = 'fake is not ready for input after 300 ms: its input box holds text: "draft"'
    .. " (clear or submit it in the terminal, then try again)"
  eq(done[1]:find(want, 1, true) ~= nil, true)
  -- The send queued after it is dropped, with the same error.
  eq(done[2], done[1])
  eq(child.lua_get("#_G.writes"), 0)
end

S["pastes after a box's text without submit"] = function()
  fake(nil, { send = { ready_timeout_ms = 300 } })
  with_box_reader()
  child.lua([[
    _G.read_box = function() return "> draft" end
    _G.send("x", { submit = false })
  ]])
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(wait_out(P .. "x" .. E), P .. "x" .. E)
end

S["shows a hidden agent that is asking something"] = function()
  fake()
  child.lua([[
    _G.s = assert(require("duet.terminal").ensure())
    vim.wait(h.timeout(3000), function() return _G.s:is_ready() end, 10)
    _G.dialog = true
    -- The screen changes without output: no send's read reuses the is_ready() read above.
    assert(h.next_ms())
    _G.win = vim.api.nvim_get_current_win()
    _G.visible_before = _G.s:is_visible()
    _G.send("z")
  ]])
  eq(child.lua_get("_G.visible_before"), false)
  eq(child.lua_get("vim.wait(h.timeout(1000), function() return _G.s:is_visible() end, 10)"), true)
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.win"), true)
  child.lua("_G.dialog = false")
  eq(wait_out(P .. "z" .. E .. "\r"), P .. "z" .. E .. "\r")
end

S["fails queued sends when the agent is stopped"] = function()
  fake()
  child.lua("_G.send('one')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua([[
    _G.dialog = true
    assert(h.next_ms())
    _G.send("two")
    _G.send("three")
    require("duet.terminal").list()[1]:stop()
  ]])
  eq(child.lua_get("_G.wait_done(3)"), { "ok", "terminal: fake was stopped", "terminal: fake was stopped" })
end

S["fails queued sends when the agent dies"] = function()
  fake()
  child.lua("_G.send('one')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua([[
    _G.dialog = true
    assert(h.next_ms())
    _G.send("two")
    vim.fn.jobstop(require("duet.terminal").list()[1].job)
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "terminal: fake exited" })
end

-- A session that ends at a step of a delivery: stop it once a write `match` ("" for any)
-- has gone out, after `delay` ms (0: on the next loop turn). _G.stopped_at is how many
-- writes had gone out then.
--
-- The stop first waits, running only fast events so that no step of the delivery runs
-- meanwhile, until the agent has read every write and libuv's loop has turned twice since
-- (a write's callback runs on a later turn). Wiping a terminal buffer while a write to its
-- pty is still pending makes Neovim spin forever: the terminal's free queues itself again
-- until the write's callback has run, which never gets the chance (term_delayed_free() in
-- Neovim's channel.c; it hung this file on Neovim 0.11.7 and nightly).
local function stop_on_write(match, delay)
  child.lua(
    [[
    local match, delay = ...
    local chan_send = vim.api.nvim_chan_send
    local armed = true
    vim.api.nvim_chan_send = function(chan, data)
      local r = chan_send(chan, data)
      if armed and (match == "" or data == match) then
        armed = false
        local function stop()
          local written, turns, read_at = #table.concat(_G.writes), 0, nil
          local check = vim.uv.new_check()
          check:start(function()
            turns = turns + 1
          end)
          local flushed = vim.wait(h.timeout(5000), function()
            if not read_at and #(_G.read(_G.out) or "") >= written then
              read_at = turns
            end
            return read_at ~= nil and turns >= read_at + 2
          end, 10, true)
          check:stop()
          check:close()
          assert(flushed, "the agent did not read the writes before the stop")
          require("duet.terminal").list()[1]:stop()
          _G.stopped_at = #_G.writes
        end
        if delay == 0 then vim.schedule(stop) else vim.defer_fn(stop, delay) end
      end
      return r
    end
  ]],
    { match, delay }
  )
end

-- The delivery ended with the stop: on_done got the terminal's error, as its `n`th call and
-- only once, and nothing was written after the stop.
local function expect_ended(n)
  local done = child.lua_get("_G.wait_done(...)", { n })
  eq(done[n], "terminal: fake was stopped")
  child.lua("h.settle(300)")
  eq(#child.lua_get("_G.done"), n)
  eq(child.lua_get("#_G.writes - _G.stopped_at"), 0)
end

S["ends the delivery when the session ends before the paste"] = function()
  fake()
  child.lua("_G.send('one')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua([[
    _G.dialog = true
    assert(h.next_ms())
    _G.send("two")
    h.settle(200) -- the delivery waits for the dialog to close
    require("duet.terminal").list()[1]:stop()
    _G.stopped_at = #_G.writes
  ]])
  expect_ended(2)
end

S["ends the delivery when the session ends during the paste"] = function()
  fake()
  child.lua("_G.send('warm-up', { submit = false })")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  stop_on_write("", 0)
  -- Several writes: the session ends after the first one.
  child.lua("_G.send(string.rep('x', 3 * 4096))")
  expect_ended(2)
  eq(child.lua_get("_G.stopped_at > 1"), true)
end

S["ends the delivery when the session ends between the paste and Enter"] = function()
  fake()
  with_box_reader()
  -- The box never shows the paste: Enter waits out the grace time.
  child.lua([[_G.read_box = function() return "> " end]])
  stop_on_write(P .. "x" .. E, 200)
  child.lua("_G.send('x', { timings = { grace_ms = 5000 } })")
  expect_ended(1)
  eq(vim.tbl_contains(child.lua_get("_G.writes"), "\r"), false)
end

S["ends the delivery when the session ends while it settles, the next send with an error"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The box shows the paste, and keeps it after Enter: the delivery waits out the settle
    -- time.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      if data ~= "\r" then
        _G.box = "> x"
      end
      return chan_send(chan, data)
    end
  ]])
  stop_on_write("\r", 200)
  child.lua([[
    _G.t0 = vim.uv.now()
    _G.send("x", { timings = { settle_ms = 10000 } })
    _G.send("y", { timings = { settle_ms = 10000 } })
  ]])
  -- Enter went in: "x" is delivered. "y", queued after it, gets the end.
  expect_ended(2)
  eq(child.lua_get("_G.done[1]"), "ok")
  -- Without waiting out the settle time.
  eq(child.lua_get("vim.uv.now() - _G.t0 < 5000"), true)
end

S["delivers a paste without submit when the session ends right after it"] = function()
  fake()
  stop_on_write("", 0)
  child.lua("_G.send('draft', { submit = false })")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  child.lua("h.settle(300)")
  eq(child.lua_get("_G.done"), { "ok" })
  eq(child.lua_get("#_G.writes - _G.stopped_at"), 0)
end

S["ends the wait after Enter when the session ends, for a paste that showed late"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The box shows each paste 400 ms after it is written (after the grace time): Enter
    -- waits out the settle time.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      if data ~= "\r" then
        vim.defer_fn(function() _G.box = "> " .. data end, 400)
      end
      return chan_send(chan, data)
    end
  ]])
  stop_on_write("\r", 100)
  child.lua([[
    local timings = { grace_ms = 200, settle_ms = 10000 }
    _G.t0 = vim.uv.now()
    _G.send("x", { timings = timings })
    _G.send("y", { timings = timings })
  ]])
  expect_ended(2)
  eq(child.lua_get("_G.done[1]"), "ok")
  eq(child.lua_get("vim.uv.now() - _G.t0 < 5000"), true)
end

S["shows an exit not seen yet instead of restarting"] = function()
  fake(
    [[if [ -e "$OUT.started" ]; then stty raw -echo; printf 'READY\r\n'; exec cat > "$OUT"; fi; touch "$OUT.started"; exit 3]]
  )
  child.lua([[
    _G.first = assert(require("duet.terminal").ensure())
    vim.wait(h.timeout(3000), function() return not _G.first:is_running() end, 10)
  ]])
  eq(child.lua_get("{ _G.first:is_running(), _G.first:is_visible() }"), { false, false })
  eq(
    child.lua_get("{ require('duet').send('hi') }"),
    { vim.NIL, "terminal: fake exited: see its terminal, then try again" }
  )
  eq(child.lua_get("{ _G.first:is_visible(), #require('duet.terminal').list() }"), { true, 1 })
  -- Seen now: the next send restarts the agent.
  eq(child.lua_get("_G.send('hi')"), true)
  eq(wait_out(P .. "hi" .. E .. "\r"), P .. "hi" .. E .. "\r")
end

S["reports a failure to show an exit not seen yet"] = function()
  fake([[exit 3]])
  child.lua([[
    _G.first = assert(require("duet.terminal").ensure())
    vim.wait(h.timeout(3000), function() return not _G.first:is_running() end, 10)
    _G.first.show = function()
      return nil, "terminal: cannot open window: boom"
    end
  ]])
  eq(child.lua_get("{ require('duet').send('hi') }"), { vim.NIL, "terminal: cannot open window: boom" })
  -- Not seen yet: the session is kept, not restarted.
  eq(child.lua_get("{ #require('duet.terminal').list(), require('duet.terminal').list()[1] == _G.first }"), { 1, true })
  -- Once it can be shown, it is shown first instead of being restarted.
  child.lua("_G.first.show = nil")
  eq(
    child.lua_get("{ require('duet').send('hi') }"),
    { vim.NIL, "terminal: fake exited: see its terminal, then try again" }
  )
  eq(child.lua_get("_G.first:is_visible()"), true)
  -- Seen now: the next send restarts the agent.
  eq(child.lua_get("_G.send('hi')"), true)
  eq(child.lua_get("require('duet.terminal').list()[1] ~= _G.first"), true)
  -- Let the new agent (`exit 3`) exit before the case ends: stopping the child while the
  -- job starts would kill it with SIGHUP and leave the runner waiting.
  eq(child.lua_get("vim.wait(h.timeout(3000), function() return #_G.done == 1 end, 10)"), true)
end

S["finds the prompt above many blank lines"] = function()
  -- READY, then 300 blank rows on a terminal tall enough to keep READY on its screen.
  child.o.lines = 400
  fake(
    [[stty raw -echo; printf 'READY\r\n'; i=0; while [ $i -lt 300 ]; do printf '\r\n'; i=$((i+1)); done; exec cat > "$OUT"]]
  )
  child.lua("_G.send('tall')")
  eq(wait_out(P .. "tall" .. E .. "\r"), P .. "tall" .. E .. "\r")
end

S["focuses the terminal with focus = true"] = function()
  fake()
  child.lua("_G.send('x', { focus = true })")
  eq(child.lua_get("vim.api.nvim_get_current_buf() == require('duet.terminal').list()[1].buf"), true)
end

S["restarts an exited agent"] = function()
  -- The first run exits at once; the restart behaves as an agent.
  fake(
    [[if [ -e "$OUT.started" ]; then stty raw -echo; printf 'READY\r\n'; exec cat > "$OUT"; fi; touch "$OUT.started"]],
    { terminal = { close_on_exit = "never" } }
  )
  child.lua([[
    _G.first = assert(require("duet.terminal").open())
    vim.wait(h.timeout(3000), function() return not _G.first:is_running() end, 10)
  ]])
  eq(child.lua_get("_G.first:is_running()"), false)
  child.lua("_G.send('again')")
  eq(wait_out(P .. "again" .. E .. "\r"), P .. "again" .. E .. "\r")
  eq(child.lua_get("require('duet.terminal').list()[1] ~= _G.first"), true)
end

S["fails when the agent is never ready"] = function()
  fake([[stty raw -echo; exec cat > "$OUT"]], { send = { ready_timeout_ms = 200 } })
  child.lua("_G.send('a'); _G.send('b')")
  local done = child.lua_get("_G.wait_done(2)")
  eq(#done, 2)
  MiniTest.expect.equality(done[1]:find("fake is not ready for input after 200 ms", 1, true) ~= nil, true)
  eq(done[2], done[1])
  eq(child.lua_get("#_G.writes"), 0)
end

S["notifies once when sends without on_done fail"] = function()
  fake([[stty raw -echo; exec cat > "$OUT"]], { send = { ready_timeout_ms = 100 } })
  child.lua("require('duet').send('a'); require('duet').send('b')")
  child.lua("vim.wait(h.timeout(3000), function() return #_G.notes > 0 end, 10); h.settle(200)")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1].level, vim.log.levels.ERROR)
  eq(notes[1].msg:find("not ready for input", 1, true) ~= nil, true)
end

S["fails when the agent exits before it is ready"] = function()
  fake([[sleep 0.2; exit 0]])
  child.lua("_G.send('a')")
  local done = child.lua_get("_G.wait_done(1)")
  eq(done[1]:find("fake exited before it was ready", 1, true) ~= nil, true)
end

S["rejects empty text"] = function()
  fake()
  eq(child.lua_get("{ require('duet').send(' \\n\\27 ') }"), { vim.NIL, "send: nothing to send" })
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
end

S["rejects a session that is not running"] = function()
  fake([[exit 0]], { terminal = { close_on_exit = "never" } })
  child.lua([[
    _G.s = assert(require("duet.terminal").open())
    vim.wait(h.timeout(3000), function() return not _G.s:is_running() end, 10)
  ]])
  eq(child.lua_get("{ require('duet').send('x', { session = _G.s }) }"), { vim.NIL, "send: fake is not running" })
end

-- read_screen reads both readiness and the box, so its failure fails the send.
local RS = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })
T["send() with read_screen"] = RS

RS["fails the sends when read_screen fails"] = function()
  fake()
  with_box_reader()
  child.lua([[
    _G.read_box = function() error("boom") end
    _G.send("x")
    _G.send("y")
  ]])
  local done = child.lua_get("_G.wait_done(2)")
  eq({ #done, done[1]:find("fake read_screen failed: .*boom") ~= nil, done[2] == done[1] }, { 2, true, true })
  eq(child.lua_get("#_G.writes"), 0)
end

RS["calls on_done after send() returns, even for a read_screen error"] = function()
  fake()
  child.lua([[
    _G.s = assert(require("duet.terminal").ensure())
    _G.ready = function() error("boom") end
    _G.r = _G.send("x")
    _G.at_return = #_G.done
  ]])
  eq(child.lua_get("{ _G.r, _G.at_return }"), { true, 0 })
  local done = child.lua_get("_G.wait_done(1)")
  eq(done[1]:find("fake read_screen failed: .*boom") ~= nil, true)
end

RS["waits after Enter while a redraw leaves the box off a ready screen"] = function()
  fake()
  with_box_reader()
  child.lua([[
    -- The box shows each paste's text 100 ms after it is written. Enter redraws the screen: ready,
    -- but with no box for 300 ms, then the box comes back cleared.
    _G.box = "> "
    _G.read_box = function() return _G.box end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      chan_send(chan, data)
      if data == "\r" then
        _G.box = nil
        vim.defer_fn(function() _G.box = "> " end, 300)
      else
        local text = data:gsub("\27%[20[01]~", "")
        vim.defer_fn(function() _G.box = "> " .. text end, 100)
      end
    end
    _G.send("x")
    _G.send("y")
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  -- The second paste went in once the box was back, not while it was off screen.
  eq(child.lua_get("_G.seen[3]"), { P .. "y" .. E, "" })
end

local R = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })
T["send() screen reads"] = R

R["read the screen once per poll tick, and once before the first write"] = function()
  fake()
  child.lua([[
    local base = require("duet.agents").get("fake")
    -- Pty height reads (each opens a tty handle) and read_screen calls so far.
    _G.counts = { tty = 0, adapter = 0 }
    local new_tty = vim.uv.new_tty
    vim.uv.new_tty = function(...)
      _G.counts.tty = _G.counts.tty + 1
      return new_tty(...)
    end
    -- The box shows a paste once it is written, and is cleared by Enter.
    _G.box = ""
    h.fake_agent({
      cmd = base.cmd,
      capabilities = base.capabilities,
      launch = base.launch,
      read_screen = function(self, lines)
        _G.counts.adapter = _G.counts.adapter + 1
        return { ready = _G.ready(self, lines), input = _G.box }
      end,
    })
    _G.s = assert(require("duet.terminal").ensure())
    assert(vim.wait(h.timeout(3000), function() return _G.s:is_ready() end, 10))
    -- What each check of a poll read, as { pty reads, adapter calls }.
    _G.ticks = {}
    local Session = require("duet.terminal").Session
    local poll = Session.poll
    Session.poll = function(self, ms, check, cb, opts)
      return poll(self, ms, function()
        local tty, adapter = _G.counts.tty, _G.counts.adapter
        local passed, err = check()
        table.insert(_G.ticks, { _G.counts.tty - tty, _G.counts.adapter - adapter })
        return passed, err
      end, cb, opts)
    end
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      _G.first_write = _G.first_write or vim.deepcopy(_G.counts)
      _G.box = data == "\r" and "" or "x"
      return chan_send(chan, data)
    end
  ]])
  -- A send to a ready agent: one read before its first write.
  -- The next millisecond first: read_once() would reuse the set-up's ready read of this one.
  child.lua("assert(h.next_ms()); _G.counts = { tty = 0, adapter = 0 }; _G.send('x')")
  eq(child.lua_get("_G.wait_done(1)"), { "ok" })
  eq(child.lua_get("_G.first_write"), { tty = 1, adapter = 1 })
  -- A send that waits for the agent (a dialog), for the paste and for Enter taken in.
  child.lua([[
    _G.ticks = {}
    _G.dialog = true
    assert(h.next_ms())
    vim.defer_fn(function() _G.dialog = false end, 200)
    _G.send("x")
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  local ticks = child.lua_get("_G.ticks")
  eq(#ticks >= 3, true)
  for i, tick in ipairs(ticks) do
    eq({ i, tick }, { i, { 1, 1 } })
  end
end

R["read the screen at most once per loop turn over whole sends"] = function()
  fake()
  child.lua([[
    local base = require("duet.agents").get("fake")
    -- The box shows a paste 100 ms after it is written (never, while _G.stuck), and is
    -- cleared by Enter.
    _G.box = ""
    _G.stuck = false
    h.fake_agent({
      cmd = base.cmd,
      capabilities = base.capabilities,
      launch = base.launch,
      read_screen = function(self, lines)
        return { ready = _G.ready(self, lines), input = _G.box }
      end,
    })
    _G.timings = { grace_ms = 300, settle_ms = 300 }
    _G.s = assert(require("duet.terminal").ensure())
    assert(vim.wait(h.timeout(3000), function() return _G.s:is_ready() end, 10))
    local chan_send = vim.api.nvim_chan_send
    vim.api.nvim_chan_send = function(chan, data)
      if data == "\r" then
        _G.box = ""
      elseif not _G.stuck then
        -- A short text goes in one write: the paste markers around it.
        vim.defer_fn(function() _G.box = data:sub(#P + 1, -#E - 1) end, 100)
      end
      return chan_send(chan, data)
    end
    -- Screen reads and pty height reads per loop turn: a turn starts with the first read
    -- after the last one ended, and ends when the callbacks queued before it have run.
    _G.turns = {}
    local turn
    local function count(kind)
      if not turn then
        turn = { read = 0, tty = 0 }
        table.insert(_G.turns, turn)
        vim.schedule(function() turn = nil end)
      end
      turn[kind] = turn[kind] + 1
    end
    local Session = require("duet.terminal").Session
    local read = Session.read
    Session.read = function(self)
      count("read")
      return read(self)
    end
    local new_tty = vim.uv.new_tty
    vim.uv.new_tty = function(...)
      count("tty")
      return new_tty(...)
    end
  ]])
  -- Sends queued while a dialog is open, then one whose paste never shows (the grace time
  -- runs out, Enter goes in anyway).
  child.lua([[
    _G.dialog = true
    assert(h.next_ms())
    vim.defer_fn(function() _G.dialog = false end, 200)
    _G.send("one", { timings = _G.timings })
    _G.send("two", { timings = _G.timings })
  ]])
  eq(child.lua_get("_G.wait_done(2)"), { "ok", "ok" })
  child.lua("_G.stuck = true; _G.send('three', { timings = _G.timings })")
  eq(child.lua_get("_G.wait_done(3)"), { "ok", "ok", "ok" })
  local turns = child.lua_get("_G.turns")
  eq(#turns >= 10, true)
  for i, turn in ipairs(turns) do
    eq({ i, turn }, { i, { read = 1, tty = 1 } })
  end
end

local C = MiniTest.new_set({ hooks = { pre_case = start, post_once = child.stop } })
T[":Duet"] = C

C["send submits the raw text"] = function()
  fake()
  child.cmd("Duet send fix  this, please")
  eq(wait_out(P .. "fix  this, please" .. E .. "\r"), P .. "fix  this, please" .. E .. "\r")
end

C["send! only pastes"] = function()
  fake()
  child.cmd("Duet! send draft")
  eq(wait_out(P .. "draft" .. E), P .. "draft" .. E)
  child.lua("h.settle(100)")
  eq(child.lua_get("_G.read(_G.out)"), P .. "draft" .. E)
end

C["send asks for the text"] = MiniTest.new_set({
  parametrize = {
    { "Duet send", "" },
    { "Duet send   ", "" },
    { "Duet send -i", "" },
    { "Duet send -i  ", "" },
    { "Duet send -i start", "start" },
    { "Duet send  -i  start {this} ", "start {this} " },
    { "Duet send -i -i start", "-i start" },
  },
})

C["send asks for the text"]["and sends what was typed"] = function(ex, default)
  fake()
  child.lua([[
    vim.ui.input = function(opts, cb)
      _G.input_opts = opts
      cb("typed text")
    end
  ]])
  child.cmd(ex)
  eq(child.lua_get("_G.input_opts"), { prompt = "duet> ", default = default })
  eq(wait_out(P .. "typed text" .. E .. "\r"), P .. "typed text" .. E .. "\r")
end

C["send takes -i only as a whole first word"] = MiniTest.new_set({
  parametrize = { { "Duet send -ix" }, { "Duet send x -i y" } },
})

C["send takes -i only as a whole first word"]["and sends the text as it is"] = function(ex)
  fake()
  child.lua("vim.ui.input = function() error('no input expected') end")
  child.cmd(ex)
  local text = ex:match("^Duet send (.*)$")
  eq(wait_out(P .. text .. E .. "\r"), P .. text .. E .. "\r")
end

---Open `a.lua` with three lines in a temporary project, as the current buffer.
local function code()
  child.lua([[
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.cmd.cd(dir)
    vim.cmd.edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "local a = 1", "local b = 2", "return a + b" })
    vim.bo.filetype = "lua"
  ]])
end

C["send expands the selection"] = function()
  fake()
  code()
  child.type_keys("j", "V", "j", ":", "Duet send Refactor {selection}<CR>")
  local want = P .. "Refactor\na.lua:L2-L3\n```lua\nlocal b = 2\nreturn a + b\n```" .. E .. "\r"
  eq(wait_out(want), want)
end

C["send expands a character-wise selection"] = function()
  fake()
  code()
  child.lua([[vim.keymap.set("x", "<F5>", "<Cmd>Duet send What is {selection}?<CR>")]])
  child.api.nvim_win_set_cursor(0, { 3, 7 })
  child.type_keys("v", "$", "h", "<F5>")
  local want = P .. "What is\na.lua:L3\n```lua\na + b\n```\n?" .. E .. "\r"
  eq(wait_out(want), want)
  eq(child.fn.mode(), "n")
end

C["send with a typed range sends whole lines, whatever was selected before"] = function()
  fake()
  code()
  child.api.nvim_win_set_cursor(0, { 2, 6 })
  child.type_keys("v", "j", "<Esc>")
  child.cmd("2,3Duet send {selection}")
  local want = P .. "a.lua:L2-L3\n```lua\nlocal b = 2\nreturn a + b\n```" .. E .. "\r"
  eq(wait_out(want), want)
end

C["send expands inline placeholders and leaves unknown ones"] = function()
  fake()
  code()
  child.api.nvim_win_set_cursor(0, { 2, 0 })
  child.cmd("Duet send Look at {this} in {file}, not {foo}")
  local want = P .. "Look at a.lua:L2 in a.lua, not {foo}" .. E .. "\r"
  eq(wait_out(want), want)
end

C["send refuses when every placeholder is empty"] = function()
  fake()
  code()
  child.cmd("Duet send Refactor {selection}")
  eq(
    child.lua_get("_G.notes[1].msg"),
    "[duet] send: nothing to send: {selection} is empty (no range or selection given: use :'<,'> or a visual-mode mapping)"
  )
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
end

C["send warns about a failed provider and sends the rest"] = function()
  fake()
  code()
  child.lua([[require("duet.context").register("broken", function() error("oops") end)]])
  child.cmd("Duet send Review {file} {broken}")
  eq(wait_out(P .. "Review a.lua" .. E .. "\r"), P .. "Review a.lua" .. E .. "\r")
  local note = child.lua_get("_G.notes[1]")
  eq(note.level, vim.log.levels.WARN)
  eq(note.msg:match("^%[duet%] send: {broken} failed: .*oops$") ~= nil, true)
end

C["ask reports a failed provider"] = function()
  fake(nil, { prompts = { mine = "Do {broken}" } })
  code()
  child.lua([[require("duet.context").register("broken", function() error("oops") end)]])
  child.cmd("Duet ask mine")
  eq(
    child.lua_get("_G.notes[1].msg"):match("^%[duet%] ask: mine: nothing to send: {broken} failed: .*oops$") ~= nil,
    true
  )
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
end

C["send from a tab with only the agent's terminal sends no selection"] = function()
  fake()
  child.lua([[
    assert(require("duet.terminal").open())
    vim.cmd("only")
    vim.cmd.stopinsert()
  ]])
  child.cmd("1,1Duet send Refactor {selection}")
  eq(
    child.lua_get("_G.notes[#_G.notes].msg"),
    "[duet] send: nothing to send: {selection} is empty (no range or selection given: use :'<,'> or a visual-mode mapping)"
  )
  child.lua("h.settle(200)")
  -- The agent created its output file when it started; nothing was written to it.
  eq(child.lua_get("_G.read(_G.out) or ''"), "")
end

C["send without text expands what was typed, with the context from before the input"] = function()
  fake()
  code()
  child.api.nvim_win_set_cursor(0, { 3, 0 })
  child.lua([[
    vim.ui.input = function(_, cb)
      -- The window changes while the input is open.
      vim.cmd("new")
      cb("Explain {this}")
    end
  ]])
  child.cmd("Duet send")
  eq(wait_out(P .. "Explain a.lua:L3" .. E .. "\r"), P .. "Explain a.lua:L3" .. E .. "\r")
end

C["ask sends a prompt template"] = function()
  fake()
  code()
  child.api.nvim_win_set_cursor(0, { 2, 0 })
  child.cmd("Duet ask explain")
  eq(wait_out(P .. "Explain a.lua:L2" .. E .. "\r"), P .. "Explain a.lua:L2" .. E .. "\r")
end

C["ask! only pastes, and uses the range"] = function()
  fake()
  code()
  child.lua([[
    local ns = vim.api.nvim_create_namespace("t")
    vim.diagnostic.set(ns, 0, {
      { lnum = 0, col = 0, severity = vim.diagnostic.severity.ERROR, message = "outside" },
      { lnum = 2, col = 0, severity = vim.diagnostic.severity.WARN, message = "inside" },
    })
  ]])
  child.cmd("2,3Duet! ask fix")
  eq(wait_out(P .. "Fix\na.lua:3: [WARN] inside" .. E), P .. "Fix\na.lua:3: [WARN] inside" .. E)
end

C["ask uses prompts from the config"] = function()
  fake(nil, { prompts = { tests = "Write tests for {file}", explain = false } })
  code()
  child.cmd("Duet ask tests")
  eq(wait_out(P .. "Write tests for a.lua" .. E .. "\r"), P .. "Write tests for a.lua" .. E .. "\r")
  child.cmd("Duet ask explain")
  eq(child.lua_get("_G.notes[#_G.notes].msg"), "[duet] ask: unknown prompt 'explain' (available: critique, fix, tests)")
end

C["ask without a name picks one"] = function()
  fake()
  code()
  child.lua([[
    vim.ui.select = function(items, opts, cb)
      _G.picked = { items = items, prompt = opts.prompt, first = opts.format_item(items[1]) }
      cb("critique")
    end
  ]])
  child.cmd("Duet ask")
  eq(
    child.lua_get("_G.picked"),
    { items = { "critique", "explain", "fix" }, prompt = "duet ask", first = "critique: Review {file}" }
  )
  eq(wait_out(P .. "Review a.lua" .. E .. "\r"), P .. "Review a.lua" .. E .. "\r")
end

C["ask sends nothing when the picker is cancelled"] = function()
  fake()
  code()
  child.lua("vim.ui.select = function(_, _, cb) cb(nil) end")
  child.cmd("Duet ask")
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
  eq(child.lua_get("_G.notes"), {})
end

C["ask reports errors"] = function()
  fake()
  code()
  child.cmd("Duet ask nope")
  eq(child.lua_get("_G.notes[1].msg"), "[duet] ask: unknown prompt 'nope' (available: critique, explain, fix)")
  child.cmd("Duet ask fix now")
  eq(child.lua_get("_G.notes[2].msg"), "[duet] ask: usage: :Duet ask [name]")
  child.cmd("Duet ask fix")
  eq(child.lua_get("_G.notes[3].msg"), "[duet] ask: fix: nothing to send: {diagnostics} is empty")
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
end

C["ask completes prompt names"] = function()
  fake()
  eq(child.fn.getcompletion("Duet ask ", "cmdline"), { "critique", "explain", "fix" })
  eq(child.fn.getcompletion("Duet ask f", "cmdline"), { "fix" })
  eq(child.fn.getcompletion("Duet ask fix ", "cmdline"), {})
end

C["duet.ask() from visual mode sends the selection and leaves visual mode"] = function()
  fake(nil, { prompts = { refactor = "Refactor {selection}" } })
  code()
  child.lua([[
    vim.keymap.set("x", "<F4>", function()
      _G.r = { require("duet").ask("refactor") }
    end)
  ]])
  child.type_keys("V", "<F4>")
  eq(child.lua_get("_G.r"), { true })
  eq(child.fn.mode(), "n")
  local want = P .. "Refactor\na.lua:L1\n```lua\nlocal a = 1\n```" .. E .. "\r"
  eq(wait_out(want), want)
end

C["duet.render() expands without sending"] = function()
  fake()
  code()
  eq(
    child.lua_get("{ require('duet').render('{file} {foo}') }"),
    { "a.lua {foo}", { used = { "file" }, empty = {}, errors = vim.empty_dict(), why = vim.empty_dict() } }
  )
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
end

C["send without text sends nothing when cancelled"] = function()
  fake()
  child.lua("vim.ui.input = function(_, cb) cb(nil) end")
  child.cmd("Duet send")
  eq(child.lua_get("#require('duet.terminal').list()"), 0)
  eq(child.lua_get("_G.notes"), {})
end

return T
