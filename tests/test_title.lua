-- Unit and integration tests of the terminal title (issue #535, duet.title): the choice of session,
-- the task text and the title text (pure, table-driven), and the options in a child Neovim with
-- fake agents whose terminal titles a test sets (OSC 0): taken over while a session is left, the
-- user's values put back, never touched with the option off. The Claude-like fake and :Duet are
-- covered by tests/e2e/test_title.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

-- The default icons, by codepoint (selene knows no `\u{…}` escape).
local HAND, CHECK, CROSS = vim.fn.nr2char(0xF256), vim.fn.nr2char(0xF058), vim.fn.nr2char(0xF057)
local HOURGLASS, SLEEP = vim.fn.nr2char(0xF252), vim.fn.nr2char(0xF04B2)
local ROBOT, ROCKET = vim.fn.nr2char(0xF06A9), vim.fn.nr2char(0xF135)

-- pick() -------------------------------------------------------------------------------------

T["pick()"] = MiniTest.new_set()

local pick_cases = {
  { name = "none", entries = {}, want = nil },
  { name = "one", entries = { { status = "starting" } }, want = 1 },
  {
    name = "needs you over busy",
    entries = { { status = "busy", at = 5 }, { status = "needs_you", at = 1 } },
    want = 2,
  },
  {
    name = "the urgency order",
    entries = {
      { status = "starting" },
      { status = "running" },
      { status = "idle" },
      { status = "busy" },
      { status = "exited" },
      { status = "done" },
      { status = "needs_you" },
    },
    want = 7,
  },
  { name = "done over exited", entries = { { status = "exited" }, { status = "done" } }, want = 2 },
  { name = "exited over busy", entries = { { status = "busy" }, { status = "exited" } }, want = 2 },
  { name = "busy over idle", entries = { { status = "idle" }, { status = "busy" } }, want = 2 },
  { name = "idle over running", entries = { { status = "running" }, { status = "idle" } }, want = 2 },
  { name = "running over starting", entries = { { status = "starting" }, { status = "running" } }, want = 2 },
  {
    name = "a tie: the one that changed last",
    entries = { { status = "busy", at = 10 }, { status = "busy", at = 30 }, { status = "busy", at = 20 } },
    want = 2,
  },
  {
    name = "a tie without times: the first",
    entries = { { status = "idle" }, { status = "idle" } },
    want = 1,
  },
  {
    name = "a tie: a time over none",
    entries = { { status = "idle" }, { status = "idle", at = 1 } },
    want = 2,
  },
}

for _, case in ipairs(pick_cases) do
  T["pick()"][case.name] = function()
    eq(require("duet.title").pick(case.entries), case.want)
  end
end

-- strip() ------------------------------------------------------------------------------------

T["strip()"] = MiniTest.new_set()

local strip_cases = {
  { name = "Claude's spinner", title = "◐ Fix login bug", want = "Fix login bug" },
  { name = "Claude's idle mark", title = "✳ Login bug in a.lua", want = "Login bug in a.lua" },
  { name = "a braille spinner", title = "⠂ Refactor the broker", want = "Refactor the broker" },
  { name = "several symbols", title = "* ◐  Task", want = "Task" },
  { name = "an emoji", title = "🤖 Task", want = "Task" },
  { name = "no spinner", title = "Claude Code", want = "Claude Code" },
  { name = "a symbol with no space after it stays", title = "#123 fix", want = "#123 fix" },
  { name = "a leading digit stays", title = "3 bugs", want = "3 bugs" },
  { name = "a non-ASCII word stays", title = "Исправить баг", want = "Исправить баг" },
  { name = "a CJK word stays", title = "修复 登录", want = "修复 登录" },
  { name = "white space around", title = "  ◐   Task  ", want = "Task" },
  { name = "control characters", title = "◐ a\tb\nc", want = "a b c" },
  { name = "a no-break space after the spinner", title = "✳\194\160Fix\194\160 bug", want = "Fix bug" },
  { name = "symbols only", title = "✳", want = "" },
  { name = "symbols and space only", title = "◐ ✳ ", want = "" },
  { name = "empty", title = "", want = "" },
}

for _, case in ipairs(strip_cases) do
  T["strip()"][case.name] = function()
    eq(require("duet.title").strip(case.title), case.want)
  end
end

T["strip()"]["letters do not depend on the current buffer's 'iskeyword'"] = function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].iskeyword = "48-57"
  local got
  vim.api.nvim_buf_call(buf, function()
    got = require("duet.title").strip("◐ Fix login bug")
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  eq(got, "Fix login bug")
end

-- task() -------------------------------------------------------------------------------------

T["task()"] = MiniTest.new_set()

local task_cases = {
  {
    name = "the agent's title",
    info = { term_title = "◐ Fix login bug", name = "duet://claude/1", agent = "claude", root = "/p/myproj" },
    want = "Fix login bug",
  },
  {
    name = "Neovim's default title: the fallback",
    info = {
      term_title = "term://~/p/myproj//123:claude",
      name = "duet://claude/1",
      agent = "claude",
      root = "/p/myproj",
    },
    want = "claude · myproj",
  },
  {
    name = "the buffer's name: the fallback",
    info = { term_title = "duet://codex/1", name = "duet://codex/1", agent = "codex", root = "/p/myproj" },
    want = "codex · myproj",
  },
  {
    name = "no title: the fallback",
    info = { agent = "codex", root = "/p/myproj/" },
    want = "codex · myproj",
  },
  {
    name = "an empty title: the fallback",
    info = { term_title = "", agent = "codex", root = "/p/myproj" },
    want = "codex · myproj",
  },
  {
    name = "nothing left once stripped: the fallback",
    info = { term_title = "✳ ", agent = "claude", root = "/p/myproj" },
    want = "claude · myproj",
  },
}

for _, case in ipairs(task_cases) do
  T["task()"][case.name] = function()
    eq(require("duet.title").task(case.info), case.want)
  end
end

-- text() -------------------------------------------------------------------------------------

T["text()"] = MiniTest.new_set()

local text_cases = {
  { name = "fits", icon = HOURGLASS, task = "Fix login bug", width = 30, want = HOURGLASS .. " Fix login bug" },
  {
    name = "cut with …",
    icon = HOURGLASS,
    task = "Refactor the broker and its registries",
    width = 20,
    want = HOURGLASS .. " Refactor the brok…",
  },
  { name = "exactly the width", icon = CHECK, task = "abcd", width = 6, want = CHECK .. " abcd" },
  { name = "one cell over", icon = CHECK, task = "abcde", width = 6, want = CHECK .. " abc…" },
  { name = "a space before the cut is dropped", icon = CHECK, task = "ab cdef", width = 6, want = CHECK .. " ab…" },
  { name = "an emoji icon: two cells", icon = "✅", task = "abcde", width = 7, want = "✅ abc…" },
  {
    name = "a wide task character is not split",
    icon = CHECK,
    task = "修复登录",
    width = 6,
    want = CHECK .. " 修…",
  },
  { name = "no icon", icon = "", task = "abcdef", width = 4, want = "abc…" },
  { name = "room for the ellipsis only", icon = CHECK, task = "abc", width = 3, want = CHECK .. " …" },
  { name = "no room after the icon", icon = "✅", task = "abc", width = 2, want = "✅" },
}

for _, case in ipairs(text_cases) do
  T["text()"][case.name] = function()
    local title = require("duet.title")
    local got = title.text(case.icon, case.task, case.width)
    eq(got, case.want)
    if vim.fn.strdisplaywidth(case.icon) + 1 < case.width then
      eq(vim.fn.strdisplaywidth(got) <= case.width, true)
    end
  end
end

T["escape()"] = function()
  eq(require("duet.title").escape("100% done %f"), "100%% done %%f")
end

T["the default icons"] = function()
  eq(require("duet.config").defaults.title.icons, {
    needs_you = HAND,
    done = CHECK,
    exited = CROSS,
    busy = HOURGLASS,
    idle = SLEEP,
    running = ROBOT,
    starting = ROCKET,
  })
end

-- Sessions in a child ------------------------------------------------------------------------

local child = h.new_child()

-- In the child: fake agents with `capabilities.status` whose terminal title is each line they
-- read (OSC 0; the line `exit` exits with 3, which keeps the terminal open), `_G.open(name)` (a
-- session in the project <home>/<name>), `_G.set_title(s, text)`, `_G.shown()` (the
-- 'titlestring' as Neovim evaluates it) and `_G.wait_title(want)` (waits for it, gives it).
local PRELUDE = [=[
  local home = ...
  -- It draws a line at start: an adapter without read_screen is ready once its output goes quiet.
  h.fake_agent({
    script = [[echo READY; while IFS= read -r line; do
      [ "$line" = exit ] && exit 3
      printf '\033]0;%s\007' "$line"
    done]],
    capabilities = {
      mcp = false,
      plan_hook = false,
      system_prompt = false,
      status = { "busy", "done", "needs_you", "idle" },
    },
  })
  _G.open = function(name)
    local root = home .. "/" .. name
    vim.fn.mkdir(root .. "/.git", "p")
    -- Not from a terminal, whose session open() would give.
    vim.cmd.tabnew()
    vim.cmd.cd(root)
    local s = assert(require("duet.terminal").open())
    assert(_G.wait(function()
      return require("duet.status").get(s) == "running"
    end))
    return s
  end
  _G.set_title = function(s, text)
    s:write(text .. "\r")
    assert(_G.wait(function()
      return vim.b[s.buf].term_title == text
    end))
  end
  _G.shown = function()
    return vim.api.nvim_eval_statusline(vim.o.titlestring, {}).str
  end
  _G.wait_title = function(want)
    _G.wait(function()
      return _G.shown() == want
    end)
    return _G.shown()
  end
]=]

---Start the child with the prelude and `setup(opts)` over the fake agent.
---@param opts? table
local function start(opts)
  child.setup()
  child.lua(PRELUDE, { child.home })
  child.lua("require('duet').setup(vim.tbl_deep_extend('force', { agent = 'fake' }, ...))", { opts or {} })
end

T["in a child"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

T["in a child"]["off: the options are never touched, and the module is not loaded"] = function()
  start()
  local got = child.lua([[
    vim.o.title = false
    vim.o.titlestring = "mine %f"
    local s = _G.open("proj")
    _G.set_title(s, "◐ Task")
    require("duet.status").report(s, "busy")
    h.settle(1200)
    return { vim.o.title, vim.o.titlestring, package.loaded["duet.title"] ~= nil }
  ]])
  eq(got, { false, "mine %f", false })
end

T["in a child"]["the agent's title with each status's icon; the user's options put back"] = function()
  start({ title = { enabled = true } })
  local got = child.lua([[
    local st = require("duet.status")
    vim.o.title = false
    vim.o.titlestring = "mine %f"
    local out = {}
    local s = _G.open("proj")
    out.running = _G.wait_title("\u{F06A9} fake · proj")
    out.title = vim.o.title
    _G.set_title(s, "◐ Fix login bug")
    -- No event: the poll reads the new title.
    out.agent_title = _G.wait_title("\u{F06A9} Fix login bug")
    st.report(s, "busy")
    out.busy = _G.shown()
    s:hide()
    st.report(s, "needs_you")
    out.needs_you = _G.shown()
    st.report(s, "done")
    out.done = _G.shown()
    s:write("exit\r")
    out.exited = _G.wait_title("\u{F057} Fix login bug")
    s:stop()
    _G.wait(function()
      return vim.o.titlestring == "mine %f"
    end)
    out.after = { vim.o.title, vim.o.titlestring }
    return out
  ]])
  eq(got, {
    running = ROBOT .. " fake · proj",
    title = true,
    agent_title = ROBOT .. " Fix login bug",
    busy = HOURGLASS .. " Fix login bug",
    needs_you = HAND .. " Fix login bug",
    done = CHECK .. " Fix login bug",
    exited = CROSS .. " Fix login bug",
    after = { false, "mine %f" },
  })
end

T["in a child"]["the most urgent session; among the same status, the one that changed last"] = function()
  start({ title = { enabled = true } })
  local got = child.lua([[
    local st = require("duet.status")
    local a = _G.open("alpha")
    local b = _G.open("beta")
    _G.set_title(a, "◐ Task A")
    _G.set_title(b, "◐ Task B")
    local out = {}
    st.report(a, "needs_you")
    st.report(b, "busy")
    out.needs_you = _G.wait_title("\u{F256} Task A")
    st.report(a, "busy")
    out.tie_a = _G.shown()
    st.report(b, "idle")
    st.report(b, "busy")
    out.tie_b = _G.shown()
    return out
  ]])
  eq(got, {
    needs_you = HAND .. " Task A",
    tie_a = HOURGLASS .. " Task A",
    tie_b = HOURGLASS .. " Task B",
  })
end

T["in a child"]["a value the user sets meanwhile is the one put back"] = function()
  start({ title = { enabled = true } })
  local got = child.lua([[
    vim.o.titlestring = "old"
    local s = _G.open("proj")
    _G.wait_title("\u{F06A9} fake · proj")
    vim.o.titlestring = "new %t"
    vim.o.title = false
    -- duet takes the title back on its next update.
    local back = _G.wait_title("\u{F06A9} fake · proj")
    s:stop()
    _G.wait(function()
      return vim.o.titlestring == "new %t"
    end)
    return { back, vim.o.title, vim.o.titlestring }
  ]])
  eq(got, { ROBOT .. " fake · proj", false, "new %t" })
end

T["in a child"]["a later setup(): the width and icons on the next update; off puts the title back"] = function()
  start({ title = { enabled = true } })
  local got = child.lua([[
    vim.o.titlestring = "mine"
    local s = _G.open("proj")
    _G.set_title(s, "◐ A task with a long name, longer than the width")
    local out = { default = _G.wait_title("\u{F06A9} A task with a long name, lo…") }
    require("duet").setup({ agent = "fake", title = { enabled = true, width = 12, icons = { running = "🤖" } } })
    out.custom = _G.wait_title("🤖 A task w…")
    out.width = vim.fn.strdisplaywidth(out.custom)
    require("duet").setup({ agent = "fake" })
    out.off = vim.o.titlestring
    h.settle(1200)
    out.still_off = vim.o.titlestring
    return out
  ]])
  eq(got, {
    -- 30 cells: the icon, a space, 27 of the task and the ellipsis.
    default = ROBOT .. " A task with a long name, lo…",
    custom = "🤖 A task w…",
    width = 12,
    off = "mine",
    still_off = "mine",
  })
end

T["in a child"]["a session the agent has not made ready yet shows the starting icon"] = function()
  start({ title = { enabled = true } })
  local got = child.lua(
    [[
    h.fake_agent({
      name = "slow",
      script = "cat",
      read_screen = function()
        return { ready = _G.slow_ready == true, reason = "not yet" }
      end,
    })
    local root = ... .. "/later"
    vim.fn.mkdir(root .. "/.git", "p")
    vim.cmd.cd(root)
    assert(require("duet.terminal").open("slow"))
    local out = { starting = _G.wait_title("\u{F135} slow · later") }
    _G.slow_ready = true
    out.running = _G.wait_title("\u{F06A9} slow · later")
    return out
  ]],
    { child.home }
  )
  eq(got, { starting = ROCKET .. " slow · later", running = ROBOT .. " slow · later" })
end

T["in a child"]["a % in the agent's title shows as is"] = function()
  start({ title = { enabled = true } })
  local got = child.lua([[
    local s = _G.open("proj")
    _G.set_title(s, "◐ 100% of %f")
    return _G.wait_title("\u{F06A9} 100% of %f")
  ]])
  eq(got, ROBOT .. " 100% of %f")
end

return T
