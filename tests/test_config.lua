local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local capture

-- The default of review.header, as config.defaults has it.
local HEADER =
  "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line."
local QUESTIONS = {
  contains = { "??" },
  starts_with = { "explain", "remind", "describe", "what is", "what are", "how does", "how do", "clarify" },
  sign = h.glyph(0xEB32),
  instructions = "Some annotations below are questions, not change requests. First answer every question: call "
    .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
    .. "(file:line, or the file). Then apply the change requests.",
}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
      capture = h.capture_notify()
    end,
    post_case = function()
      capture.restore()
    end,
  },
})

local function config()
  return require("duet.config")
end

T["get() before setup() returns the defaults"] = function()
  eq(config().get(), config().defaults)
end

T["the default review.header names every line marker"] = MiniTest.new_set({
  parametrize = { { "(+)" }, { "(-)" }, { "( )" } },
})

-- A document review has only ( ) lines, so the header must not describe the diff's alone (#295).
T["the default review.header names every line marker"]["names"] = function(marker)
  local header = config().defaults.review.header
  eq(header:find(marker, 1, true) ~= nil, true)
end

T["merge"] = MiniTest.new_set()

local merge_cases = {
  {
    name = "nested table merges",
    opts = { terminal = { layout = "right", float = { width = 0.5 } }, review = { a = { b = 1 } } },
    check = function(c)
      eq(c.terminal.layout, "right")
      eq(c.terminal.float, { width = 0.5, height = 0.9, border = "rounded" })
      eq(c.terminal.keys, {
        ["<C-q>"] = "normal_mode",
        gf = "open_link",
        ["<CR>"] = "open_link",
        ["]l"] = "next_link",
        ["[l"] = "prev_link",
        ["<C-LeftMouse>"] = "open_link_mouse",
      })
      eq(c.review, {
        a = { b = 1 },
        worktree_buffer = true,
        icons = true,
        annotation_sign = h.glyph(0xEA6B),
        header = HEADER,
        key_guard_ms = 1000,
        questions = QUESTIONS,
        explain = {
          next_step = "]s",
          prev_step = "[s",
          next_group = "]g",
          prev_group = "[g",
          mark_group = "gR",
          page = "gm",
          sign = h.glyph(0xEB70),
          markdown = true,
        },
      })
      eq(c.agent, "claude")
    end,
  },
  {
    name = "terminal keys replace a default spelled differently",
    opts = { terminal = { keys = { ["<cr>"] = false, ["<C-Q>"] = "hide" } } },
    check = function(c)
      eq(c.terminal.keys, {
        ["<C-Q>"] = "hide",
        ["<cr>"] = false,
        gf = "open_link",
        ["]l"] = "next_link",
        ["[l"] = "prev_link",
        ["<C-LeftMouse>"] = "open_link_mouse",
      })
    end,
  },
  {
    name = "mouse keys spelled differently replace the default",
    opts = { terminal = { keys = { ["<c-leftmouse>"] = false, ["<C-M-LeftMouse>"] = "open_link_mouse" } } },
    check = function(c)
      eq(c.terminal.keys["<C-LeftMouse>"], nil)
      eq(c.terminal.keys["<c-leftmouse>"], false)
      eq(c.terminal.keys["<C-M-LeftMouse>"], "open_link_mouse")
    end,
  },
  {
    name = "terminal keys spelled like a default replace it",
    opts = { terminal = { keys = { ["<CR>"] = "hide" } } },
    check = function(c)
      eq(c.terminal.keys["<CR>"], "hide")
    end,
  },
  {
    name = "scalar overrides",
    opts = { agent = "other", log_level = "debug" },
    check = function(c)
      eq(c.agent, "other")
      eq(c.log_level, "debug")
    end,
  },
  {
    name = "list replaces list",
    setup_first = { agents = { x = { cmd = { "claude", "--a", "--b" } } } },
    opts = { agents = { x = { cmd = { "x" } } } },
    check = function(c)
      eq(c.agents.x.cmd, { "x" })
    end,
  },
  {
    name = "a list option replaces the default list",
    opts = { links = { replace_filetypes = { "starter" } } },
    check = function(c)
      eq(c.links.replace_filetypes, { "starter" })
      eq(c.links.debounce_ms, 100)
    end,
  },
  {
    name = "an empty list replaces the default list",
    opts = { links = { replace_filetypes = {} } },
    check = function(c)
      eq(c.links.replace_filetypes, {})
    end,
  },
  {
    name = "setup() twice does not stack",
    setup_first = { review = { a = 1 } },
    opts = { review = { b = 2 } },
    check = function(c)
      eq(c.review, {
        b = 2,
        worktree_buffer = true,
        icons = true,
        annotation_sign = h.glyph(0xEA6B),
        header = HEADER,
        key_guard_ms = 1000,
        questions = QUESTIONS,
        explain = {
          next_step = "]s",
          prev_step = "[s",
          next_group = "]g",
          prev_group = "[g",
          mark_group = "gR",
          page = "gm",
          sign = h.glyph(0xEB70),
          markdown = true,
        },
      })
    end,
  },
  {
    name = "setup(nil) gives the defaults",
    opts = nil,
    check = function(c)
      eq(c, require("duet.config").defaults)
    end,
  },
  {
    name = "setup({}) gives the defaults",
    opts = {},
    check = function(c)
      eq(c, require("duet.config").defaults)
    end,
  },
}

for _, case in ipairs(merge_cases) do
  T["merge"][case.name] = function()
    if case.setup_first then
      eq(config().setup(case.setup_first), true)
    end
    eq(config().setup(case.opts), true)
    -- Merging is independent of unknown-key warnings, which are tested below.
    case.check(config().get())
  end
end

T["merge"]["does not alias user tables or mutate the defaults"] = function()
  local opts = { agents = { x = { cmd = { "a" } } } }
  config().setup(opts)
  opts.agents.x.cmd[1] = "changed"
  eq(config().get().agents.x.cmd, { "a" })
  eq(config().defaults.agents, {})
end

T["validation error"] = MiniTest.new_set({
  parametrize = {
    { "table option given a string", { terminal = "x" }, "terminal: expected table, got string" },
    { "unknown level name", { log_level = "loud" }, "^log_level: expected .* got loud$" },
    { "out-of-range level number", { log_level = 42 }, "^log_level: expected .* got 42$" },
    { "string option given a number", { agent = 1 }, "agent: expected string, got number" },
    { "non-table opts", "str", "config: expected table, got string" },
    { "agent entry not a table", { agents = { claude = "x" } }, "^agents.claude: expected table" },
    { "agent cmd as a string", { agents = { claude = { cmd = "claude" } } }, "^agents.claude.cmd: expected" },
    { "agent cmd empty", { agents = { claude = { cmd = {} } } }, "^agents.claude.cmd: expected" },
    { "agent args with a number", { agents = { claude = { args = { 1 } } } }, "^agents.claude.args: expected" },
    { "agent env with a number", { agents = { claude = { env = { A = 1 } } } }, "^agents.claude.env: expected" },
    { "unknown layout", { terminal = { layout = "top" } }, "^terminal.layout: expected" },
    { "zero float width", { terminal = { float = { width = 0 } } }, "^terminal.float.width: expected" },
    { "split height as a string", { terminal = { split = { height = "1" } } }, "^terminal.split.height: expected" },
    {
      "negative min_code_width",
      { terminal = { split = { min_code_width = -1 } } },
      "^terminal.split.min_code_width: expected",
    },
    {
      "infinite min_code_width",
      { terminal = { split = { min_code_width = math.huge } } },
      "^terminal.split.min_code_width: expected",
    },
    {
      "fractional min_code_height",
      { terminal = { split = { min_code_height = 0.5 } } },
      "^terminal.split.min_code_height: expected",
    },
    { "border as a number", { terminal = { float = { border = 1 } } }, "^terminal.float.border: expected" },
    {
      "border list of 3",
      { terminal = { float = { border = { "a", "b", "c" } } } },
      "^terminal.float.border: expected",
    },
    { "close_on_exit unknown", { terminal = { close_on_exit = "yes" } }, "^terminal.close_on_exit: expected" },
    { "close_on_exit as a boolean", { terminal = { close_on_exit = true } }, "^terminal.close_on_exit: expected" },
    { "unknown key action", { terminal = { keys = { ["<C-x>"] = "nope" } } }, "^terminal.keys.<C%-x>: expected" },
    { "negative submit delay", { send = { submit_delay_ms = -1 } }, "^send.submit_delay_ms: expected" },
    { "fractional ready timeout", { send = { ready_timeout_ms = 1.5 } }, "^send.ready_timeout_ms: expected" },
    {
      "replace_filetypes as a string",
      { links = { replace_filetypes = "alpha" } },
      "^links.replace_filetypes: expected",
    },
    {
      "replace_filetypes with a number",
      { links = { replace_filetypes = { "alpha", 1 } } },
      "^links.replace_filetypes: expected",
    },
    {
      "questions.contains as a string",
      { review = { questions = { contains = "??" } } },
      "^review.questions.contains: expected",
    },
    {
      "questions.starts_with with a number",
      { review = { questions = { starts_with = { "why", 1 } } } },
      "^review.questions.starts_with: expected",
    },
    { "questions.sign of 3 cells", { review = { questions = { sign = "???" } } }, "^review.questions.sign: expected" },
    { "questions.sign empty", { review = { questions = { sign = "" } } }, "^review.questions.sign: expected" },
    {
      "questions.instructions as false",
      { review = { questions = { instructions = false } } },
      "^review.questions.instructions: expected",
    },
    { "watch as a boolean", { watch = false }, "^watch: expected table" },
    { "watch enabled as a string", { watch = { enabled = "yes" } }, "^watch.enabled: expected" },
    { "negative watch debounce", { watch = { debounce_ms = -1 } }, "^watch.debounce_ms: expected" },
    { "watch autoread as a number", { watch = { autoread = 1 } }, "^watch.autoread: expected" },
    { "zero tool timeout", { tool_timeout_ms = 0 }, "^tool_timeout_ms: expected positive integer" },
    { "tool timeout past 2^31 - 1", { tool_timeout_ms = 2147483648 }, "^tool_timeout_ms: expected positive" },
    { "huge tool timeout", { tool_timeout_ms = 1e15 }, "^tool_timeout_ms: expected positive integer up to" },
    { "system_prompt as true", { system_prompt = true }, "^system_prompt: expected string or false" },
    { "zero plan timeout", { plan = { timeout = 0 } }, "^plan.timeout: expected positive integer %(seconds%)" },
    { "fractional plan timeout", { plan = { timeout = 1.5 } }, "^plan.timeout: expected positive integer" },
    { "plan approve unknown", { plan = { approve = "yes" } }, "^plan.approve: expected" },
    { "plan enabled as a string", { plan = { enabled = "yes" } }, "^plan.enabled: expected" },
    { "prompts as a string", { prompts = "x" }, "^prompts: expected table of prompts" },
    { "prompt name with a space", { prompts = { ["write tests"] = "x" } }, "^prompts: expected table of prompts" },
    { "prompt name with a dot", { prompts = { ["a.b"] = "x" } }, "^prompts: expected table of prompts" },
    { "prompt as a number", { prompts = { fix = 1 } }, "^prompts.fix: expected" },
    { "prompt as true", { prompts = { fix = true } }, "^prompts.fix: expected" },
    {
      "key action under a dotted lhs",
      { terminal = { keys = { ["<M-.>"] = "hid" } } },
      "^terminal.keys.<M%-.>: expected",
    },
    {
      "the same key for the next and the previous step",
      { review = { explain = { prev_step = "]s" } } },
      "^review.explain: next_step and prev_step are the same key %(%]s, %]s%)",
    },
    {
      "a step key of the review's own",
      { review = { explain = { next_step = "<tab>" } } },
      "^review.explain.next_step: <tab> is a key of the review",
    },
    {
      "the explanation's r as a step key",
      { review = { explain = { prev_step = "r" } } },
      "^review.explain.prev_step: r is a key of the review",
    },
    {
      "a group key of the review's own",
      { review = { explain = { mark_group = "R" } } },
      "^review.explain.mark_group: R is a key of the review",
    },
    {
      "the review's q as the next group key",
      { review = { explain = { next_group = "q" } } },
      "^review.explain.next_group: q is a key of the review",
    },
    {
      "a group key the same as a step key",
      { review = { explain = { next_group = "]s" } } },
      "^review.explain: next_step and next_group are the same key %(%]s, %]s%)",
    },
    {
      "two group keys the same",
      { review = { explain = { mark_group = "[g" } } },
      "^review.explain: prev_group and mark_group are the same key %(%[g, %[g%)",
    },
    {
      "group keys the same as typed",
      { review = { explain = { next_group = "<C-g>", prev_group = "<c-G>" } } },
      "^review.explain: next_group and prev_group are the same key %(<C%-g>, <c%-G>%)",
    },
    {
      "a step key that is the start of the review's keys",
      { review = { explain = { next_step = "]" } } },
      "^review.explain.next_step: %] is the start of the review's key %]a",
    },
    {
      "a group key that is the start of the review's keys",
      { review = { explain = { prev_group = "[" } } },
      "^review.explain.prev_group: %[ is the start of the review's key %[a",
    },
    {
      "a step key that starts with a review key",
      { review = { explain = { prev_step = "]cx" } } },
      "^review.explain.prev_step: %]cx starts with the review's key %]c",
    },
    {
      "a step key that is the start of a group key",
      { review = { explain = { prev_step = "g", mark_group = "gR" } } },
      "^review.explain: prev_step %(g%) is the start of mark_group %(gR%)",
    },
    {
      "a group key that starts with a step key",
      { review = { explain = { next_group = "]sg" } } },
      "^review.explain: next_step %(%]s%) is the start of next_group %(%]sg%)",
    },
    {
      "group keys, one the start of the other as typed",
      { review = { explain = { next_group = "<C-g>", prev_group = "<c-G>x" } } },
      "^review.explain: next_group %(<C%-g>%) is the start of prev_group %(<c%-G>x%)",
    },
    {
      "a step key that is the start of the file's own buffer keys (the default local leader)",
      { review = { explain = { next_step = "\\" } } },
      "^review.explain.next_step: \\ is the start of the review's key <LocalLeader>q %(\\q%)$",
    },
    {
      "a group key of the file's own buffer",
      { review = { explain = { mark_group = "<LocalLeader>@" } } },
      "^review.explain.mark_group: <LocalLeader>@ is the review's key <LocalLeader>@ %(\\@%)$",
    },
    {
      "a group key that is a key of the file's own buffer as typed",
      { review = { explain = { next_group = "\\a" } } },
      "^review.explain.next_group: \\a is the review's key <LocalLeader>a %(\\a%)$",
    },
    {
      "a group key that starts with a key of the file's own buffer",
      { review = { explain = { prev_group = "\\rx" } } },
      "^review.explain.prev_group: \\rx starts with the review's key <LocalLeader>r %(\\r%)$",
    },
    {
      "a group key that is the file's own buffer's help key",
      { review = { explain = { next_group = "<LocalLeader>?" } } },
      "^review.explain.next_group: <LocalLeader>%? is the review's key <LocalLeader>%? %(\\%?%)$",
    },
    {
      "a group key that is the file's own buffer's reload key as typed",
      { review = { explain = { prev_group = "\\R" } } },
      "^review.explain.prev_group: \\R is the review's key <LocalLeader>R %(\\R%)$",
    },
    {
      "a group key that is the file's own buffer's panel key",
      { review = { explain = { mark_group = "<LocalLeader>f" } } },
      "^review.explain.mark_group: <LocalLeader>f is the review's key <LocalLeader>f %(\\f%)$",
    },
    {
      "a page key that is the file's own buffer's filter key",
      { review = { explain = { page = "<LocalLeader>F" } } },
      "^review.explain.page: <LocalLeader>F is the review's key <LocalLeader>F %(\\F%)$",
    },
    {
      "a group key that is not a key",
      { review = { explain = { prev_group = "a b" } } },
      "^review.explain.prev_group: expected",
    },
    { "diagrams.cmd as a string", { diagrams = { cmd = "mmdflux" } }, "^diagrams.cmd: expected" },
    { "diagrams.cmd empty", { diagrams = { cmd = {} } }, "^diagrams.cmd: expected" },
    { "diagrams.cmd true", { diagrams = { cmd = true } }, "^diagrams.cmd: expected" },
    { "diagrams.cmd with a number", { diagrams = { cmd = { "mmdflux", 1 } } }, "^diagrams.cmd: expected" },
    { "diagrams.timeout_ms zero", { diagrams = { timeout_ms = 0 } }, "^diagrams.timeout_ms: expected" },
    { "diagrams.timeout_ms fractional", { diagrams = { timeout_ms = 1.5 } }, "^diagrams.timeout_ms: expected" },
  },
})

T["validation error"]["%s"] = function(_, opts, pattern)
  config().setup({ agent = "previous" })
  local ok, err = config().setup(opts)
  eq(ok, nil)
  ---@cast err string
  eq(err:match(pattern) ~= nil, true)
  -- The previous config is kept.
  eq(config().get().agent, "previous")
  eq(#capture.messages, 1)
  eq(capture.messages[1].level, vim.log.levels.ERROR)
  eq(vim.startswith(capture.messages[1].msg, "[duet] invalid config: "), true)
end

T["the explanation's keys: a valid custom set"] = function()
  local explain = { next_step = "gn", prev_step = "gp", next_group = "gj", prev_group = "gk", mark_group = "gm" }
  eq(config().setup({ review = { explain = explain } }), true)
  eq(config().get().review.explain, vim.tbl_extend("force", explain, { sign = h.glyph(0xEB70), markdown = true }))
end

-- A config written before the group keys sets a step key to a group key's default: that default
-- yields (no key), and setup() works; a group key the user set never yields.
T["the explanation's keys: a group key's default yields to a step key set"] = MiniTest.new_set({
  parametrize = {
    {
      "next_step on ]g",
      { next_step = "]g" },
      { next_step = "]g", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
    },
    {
      "prev_step on gR",
      { prev_step = "gR" },
      { next_step = "]s", prev_step = "gR", next_group = "]g", prev_group = "[g", page = "gm" },
    },
    {
      "step keys on other keys: none yields",
      { next_step = "]G", prev_step = "gr" },
      { next_step = "]G", prev_step = "gr", next_group = "]g", prev_group = "[g", mark_group = "gR", page = "gm" },
    },
    {
      "prev_step on the start of gR",
      { prev_step = "g" },
      { next_step = "]s", prev_step = "g", next_group = "]g", prev_group = "[g" },
    },
    {
      "next_step on a key that starts with ]g",
      { next_step = "]gg" },
      { next_step = "]gg", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
    },
    {
      "two step keys on two group keys",
      { next_step = "]g", prev_step = "[g" },
      { next_step = "]g", prev_step = "[g", mark_group = "gR", page = "gm" },
    },
  },
})

T["the explanation's keys: a group key's default yields to a step key set"]["%s"] = function(_, user, expected)
  eq(config().setup({ review = { explain = user } }), true)
  eq(capture.messages, {})
  eq(config().get().review.explain, vim.tbl_extend("force", expected, { sign = h.glyph(0xEB70), markdown = true }))
end

T["the explanation's keys: a group key set never yields"] = function()
  local ok, err = config().setup({ review = { explain = { next_step = "]g", next_group = "]g" } } })
  eq(ok, nil)
  eq(err, "review.explain: next_step and next_group are the same key (]g, ]g)")
  ok, err = config().setup({ review = { explain = { prev_step = "g", mark_group = "gR" } } })
  eq(ok, nil)
  eq(err, "review.explain: prev_step (g) is the start of mark_group (gR)")
end

-- The explanation's keys are review.explain; review.walkthrough is gone (no alias): an unknown
-- option, warned about, and the rest of the config applies.
T["the explanation's keys: review.explain sets them, review.walkthrough is unknown"] = function()
  eq(config().setup({ review = { explain = { next_step = "]e" } } }), true)
  eq(capture.messages, {})
  eq(config().get().review.explain.next_step, "]e")
  eq(config().explain_keys().next_step, "]e")
  eq(config().get().review.walkthrough, nil)

  eq(config().setup({ review = { walkthrough = { next_step = "]w" } }, terminal = { layout = "float" } }), true)
  eq(capture.messages, {
    { msg = "[duet] unknown option(s): review.walkthrough", level = vim.log.levels.WARN },
  })
  eq(config().get().terminal.layout, "float")
  eq(config().get().review.explain.next_step, "]s")
  eq(config().explain_keys().next_step, "]s")
  eq(config().schema["review.walkthrough"], nil)
  eq(config().defaults.review.walkthrough, nil)
end

-- The explanation's keys as an explanation maps them (explain_keys()): setup()'s check again
-- with the leaders of now. Each case sets the leaders, runs setup(), sets the leaders again, then
-- checks the keys kept and the problems.
T["the explanation's keys at map time"] = MiniTest.new_set({
  hooks = {
    post_case = function()
      vim.g.mapleader = nil
      vim.g.maplocalleader = nil
    end,
  },
  parametrize = {
    {
      "no leader change: every key, no problem",
      { leader = " " },
      { next_group = "<Leader>a" },
      { leader = " " },
      {
        next_step = "]s",
        prev_step = "[s",
        next_group = "<Leader>a",
        prev_group = "[g",
        mark_group = "gR",
        page = "gm",
      },
      {},
    },
    {
      "a mapleader set later makes a key the review's ]a",
      { leader = " " },
      { next_group = "<Leader>a" },
      { leader = "]" },
      { next_step = "]s", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
      { 'review.explain.next_group: <Leader>a (]a) is the review\'s key ]a, with mapleader "]": left out' },
    },
    {
      "a mapleader set later makes a key the start of a review key",
      { leader = " " },
      { prev_step = "<Leader>" },
      { leader = "[" },
      { next_step = "]s", next_group = "]g", prev_group = "[g", mark_group = "gR", page = "gm" },
      {
        'review.explain.prev_step: <Leader> ([) is the start of the review\'s key [a, with mapleader "[": left out',
      },
    },
    {
      "a key that starts with the file's own buffer key once maplocalleader changes",
      { localleader = "," },
      { mark_group = "\\qx" },
      { localleader = "\\" },
      { next_step = "]s", prev_step = "[s", next_group = "]g", prev_group = "[g", page = "gm" },
      {
        "review.explain.mark_group: \\qx starts with the review's key <LocalLeader>q (\\q), "
          .. 'with maplocalleader "\\": left out',
      },
    },
    {
      "two explanation keys the same once the leader changes: the later one is left out",
      { leader = " " },
      { next_step = "<Leader>s", prev_group = "gs" },
      { leader = "g" },
      { next_step = "<Leader>s", prev_step = "[s", next_group = "]g", mark_group = "gR", page = "gm" },
      { 'review.explain.prev_group: gs is the same key as next_step <Leader>s (gs), with mapleader "g": left out' },
    },
    {
      "an explanation key the start of an earlier one",
      { leader = " " },
      { next_step = "<Leader>sx", mark_group = "zs" },
      { leader = "z" },
      { next_step = "<Leader>sx", prev_step = "[s", next_group = "]g", prev_group = "[g", page = "gm" },
      { 'review.explain.mark_group: zs is the start of next_step <Leader>sx (zsx), with mapleader "z": left out' },
    },
  },
})

---Set the leaders `l` (`leader`, `localleader`; nil: unset).
---@param l { leader?: string, localleader?: string }
local function set_leaders(l)
  vim.g.mapleader = l.leader
  vim.g.maplocalleader = l.localleader
end

T["the explanation's keys at map time"]["%s"] = function(_, before, user, after, keys, problems)
  set_leaders(before)
  eq(config().setup({ review = { explain = user } }), true)
  set_leaders(after)
  local got, why = config().explain_keys()
  eq(got, vim.tbl_extend("force", keys, { sign = h.glyph(0xEB70), markdown = true }))
  eq(why, problems)
  -- The config itself is not changed.
  eq(
    config().get().review.explain,
    vim.tbl_extend("force", {
      next_step = "]s",
      prev_step = "[s",
      next_group = "]g",
      prev_group = "[g",
      mark_group = "gR",
      page = "gm",
      sign = h.glyph(0xEB70),
      markdown = true,
    }, user)
  )
  eq(capture.messages, {})
end

-- A group key's default yields (silently, no problem line) to a step key the user set that
-- overlaps it with the leaders of map time, whatever it did at setup(). Each case sets the
-- leaders, runs setup(), sets the leaders again, then checks the keys kept and the problems.
T["the explanation's keys at map time: a group key's default yields with the leaders of now"] = MiniTest.new_set({
  hooks = {
    post_case = function()
      vim.g.mapleader = nil
      vim.g.maplocalleader = nil
    end,
  },
  parametrize = {
    {
      "an overlap at setup() gone at map time: the default is back",
      { leader = "]" },
      { next_step = "<Leader>g" },
      { leader = " " },
      {
        next_step = "<Leader>g",
        prev_step = "[s",
        next_group = "]g",
        prev_group = "[g",
        mark_group = "gR",
        page = "gm",
      },
    },
    {
      "no overlap at setup(), one at map time: the default is left out",
      { leader = " " },
      { next_step = "<Leader>g" },
      { leader = "]" },
      { next_step = "<Leader>g", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
    },
    {
      "an overlap at setup() and at map time: the default stays out",
      { leader = "]" },
      { next_step = "<Leader>g" },
      { leader = "]" },
      { next_step = "<Leader>g", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
    },
    {
      "a step key the start of a default at map time",
      { leader = "z" },
      { prev_step = "<Leader>" },
      { leader = "g" },
      { next_step = "]s", prev_step = "<Leader>", next_group = "]g", prev_group = "[g" },
    },
    {
      "a group key the user set does not yield",
      { leader = " " },
      { next_step = "<Leader>g", next_group = "]g" },
      { leader = "]" },
      { next_step = "<Leader>g", prev_step = "[s", prev_group = "[g", mark_group = "gR", page = "gm" },
      {
        'review.explain.next_group: ]g is the same key as next_step <Leader>g (]g), with mapleader "]": left out',
      },
    },
  },
})

T["the explanation's keys at map time: a group key's default yields with the leaders of now"]["%s"] = function(
  _,
  before,
  user,
  after,
  keys,
  problems
)
  set_leaders(before)
  eq(config().setup({ review = { explain = user } }), true)
  set_leaders(after)
  local got, why = config().explain_keys()
  eq(got, vim.tbl_extend("force", keys, { sign = h.glyph(0xEB70), markdown = true }))
  eq(why, problems or {})
  eq(capture.messages, {})
  -- The leaders back as they were at setup(): the keys setup() kept.
  set_leaders(before)
  eq(config().explain_keys(), config().get().review.explain)
end

T["the explanation's keys at map time: the keys of the last setup() that worked"] = function()
  vim.g.mapleader = "]"
  eq(config().setup({ review = { explain = { next_step = "<Leader>g" } } }), true)
  -- An invalid setup() keeps the previous config, and the keys the user set in it.
  eq(config().setup({ review = { explain = { next_step = 1 } } }), nil)
  vim.g.mapleader = " "
  eq(config().explain_keys().next_group, "]g")
  vim.g.mapleader = "]"
  eq(config().explain_keys().next_group, nil)
  vim.g.mapleader = nil
end

T["review.explain.markdown: a boolean, not a key"] = function()
  eq(config().setup({ review = { explain = { markdown = false } } }), true)
  eq(config().get().review.explain.markdown, false)
  local keys, problems = config().explain_keys()
  eq(keys.markdown, false)
  eq(problems, {})
  eq(capture.messages, {})
  eq(config().setup({ review = { explain = { markdown = "yes" } } }), nil)
  eq(capture.messages[1].msg:find("review.explain.markdown", 1, true) ~= nil, true)
end

-- review.explain.page (#579): a key, checked like the other explanation keys; its default
-- yields to a step or group key the user set that overlaps it, so a config written before it
-- keeps working.
T["review.explain.page"] = MiniTest.new_set({
  parametrize = {
    { "the default", {}, { ok = true, page = "gm" } },
    { "a user's own key", { page = "gD" }, { ok = true, page = "gD" } },
    { "a review key", { page = "a" }, { err = "review.explain.page: a is a key of the review" } },
    {
      "the start of a review key",
      { page = "]" },
      { err = "review.explain.page: ] is the start of the review's key ]a" },
    },
    {
      "a step key set with it",
      { next_step = "gm", page = "gm" },
      { err = "review.explain: next_step and page are the same key (gm, gm)" },
    },
    {
      "a group key set with it",
      { mark_group = "gx", page = "g" },
      { err = "review.explain: page (g) is the start of mark_group (gx)" },
    },
    { "its default yields to a step key set", { next_step = "gm" }, { ok = true, page = nil } },
    { "its default yields to a group key set", { mark_group = "g" }, { ok = true, page = nil } },
    { "a step key on another key: it stays", { next_step = "gn" }, { ok = true, page = "gm" } },
  },
})

T["review.explain.page"]["%s"] = function(_, user, want)
  local ok, err = config().setup({ review = { explain = user } })
  if want.err then
    eq({ ok, err }, { nil, want.err })
    return
  end
  eq(ok, true)
  eq(capture.messages, {})
  eq(config().get().review.explain.page, want.page)
  local keys, problems = config().explain_keys()
  eq({ keys.page, problems }, { want.page, {} })
end

-- review.explain.diagram is gone (no alias): an unknown option, warned about, and the rest of
-- the config applies; the page key stays its default.
T["review.explain.diagram is unknown: the page key is review.explain.page"] = function()
  eq(config().setup({ review = { explain = { diagram = "gD" } }, terminal = { layout = "float" } }), true)
  eq(capture.messages, {
    { msg = "[duet] unknown option(s): review.explain.diagram", level = vim.log.levels.WARN },
  })
  eq(config().get().terminal.layout, "float")
  eq(config().get().review.explain.page, "gm")
  eq(config().explain_keys().page, "gm")
  eq(config().schema["review.explain.diagram"], nil)
end

T["diagrams: cmd a list or false, unset by default; timeout_ms 5000 by default"] = function()
  eq(config().get().diagrams, { timeout_ms = 5000 })
  eq(config().setup({ diagrams = { cmd = false } }), true)
  eq(config().get().diagrams, { cmd = false, timeout_ms = 5000 })
  eq(config().setup({ diagrams = { cmd = { "mermaid-ascii", "-x", "2" }, timeout_ms = 100 } }), true)
  eq(config().get().diagrams, { cmd = { "mermaid-ascii", "-x", "2" }, timeout_ms = 100 })
  eq(capture.messages, {})
end

T["a plan timeout of more than 2^31 - 1 ms is valid: it is in seconds, for the agent"] = function()
  eq(config().setup({ plan = { timeout = 3000000 } }), true)
  eq(config().get().plan.timeout, 3000000)
end

T["unknown keys"] = MiniTest.new_set({
  parametrize = {
    { "top-level key", { foo = 1 }, "foo" },
    { "nested key", { terminal = { bar = 1 } }, "terminal.bar" },
    { "several keys in one warning", { foo = 1, bar = { baz = 1 } }, "bar, foo" },
    { "key inside an open map", { agents = { anything = { cmd = { "x" } } } }, nil },
    { "list values are not keys", { agents = { x = { args = { "a", "b" } } } }, nil },
    { "agent env keys are not options", { agents = { x = { env = { FOO = "1" }, args = {} } } }, nil },
    { "terminal keys are not options", { terminal = { keys = { ["<C-q>"] = false, ["<C-x>"] = "hide" } } }, nil },
    { "dotted terminal keys are not options", { terminal = { keys = { ["<M-.>"] = "hide" } } }, nil },
    { "prompt names are not options", { prompts = { mine = "Do {file}", explain = false } }, nil },
    { "prompt names with - and _", { prompts = { ["write-tests"] = "x", fix_all = "y" } }, nil },
  },
})

T["unknown keys"]["%s"] = function(_, opts, expected)
  eq(config().setup(opts), true)
  if expected == nil then
    eq(capture.messages, {})
  else
    eq(capture.messages, { { msg = "[duet] unknown option(s): " .. expected, level = vim.log.levels.WARN } })
  end
end

T["prompts merge with the defaults"] = function()
  eq(config().setup({ prompts = { tests = "Test {file}", fix = false } }), true)
  eq(
    config().get().prompts,
    { critique = "Review {file}", explain = "Explain {this}", fix = false, tests = "Test {file}" }
  )
end

T["schema"] = MiniTest.new_set()

local test_schema = {
  agents = { type = "table", open = true },
  ["agents.*.cmd"] = { type = "table", optional = true },
  terminal = { type = "table" },
  ["terminal.layout"] = { type = "string" },
}

local schema_cases = {
  { name = "wildcard validates per-entry fields", opts = { agents = { a = { cmd = "x" } } }, err = "agents.a.cmd" },
  { name = "wildcard accepts a valid value", opts = { agents = { a = { cmd = { "x" } } } }, unknown = {} },
  { name = "open map allows any key", opts = { agents = { a = { other = 1 } } }, unknown = {} },
  { name = "known sub-key validates", opts = { terminal = { layout = 1 } }, err = "terminal.layout" },
  { name = "unknown sub-key is reported", opts = { terminal = { size = 1 } }, unknown = { "terminal.size" } },
}

for _, case in ipairs(schema_cases) do
  T["schema"][case.name] = function()
    local ok, err, unknown = config().validate(case.opts, test_schema)
    if case.err then
      eq(ok, false)
      ---@cast err string
      eq(vim.startswith(err, case.err .. ":"), true)
    else
      eq({ ok, err, unknown }, { true, nil, case.unknown })
    end
  end
end

T["user_opts() records the last options"] = function()
  eq(config().user_opts(), nil)
  config().setup({ foo = 1 })
  eq(config().user_opts(), { foo = 1 })
end

return T
