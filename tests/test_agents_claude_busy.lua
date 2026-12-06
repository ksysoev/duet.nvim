-- Tests of the Claude Code adapter's busy reading (duet.agents.claude.screen.busy, #479), apart
-- from tests/test_agents_claude.lua, which reads every capture through read_screen.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

-- #479: whether the screen shows Claude Code working, on a parsed screen with a live box.
T["busy()"] = MiniTest.new_set()

local RULE = ("─"):rep(40)
local busy_cases = {
  { name = "a spinner while it thinks", rows = { "✳ Nucleating… (1s · ↓ 36 tokens · thinking)" }, want = true },
  { name = "a spinner with no detail", rows = { "· Wrangling…" }, want = true },
  { name = "a spinner glyph *", rows = { "* Thinking…" }, want = true },
  { name = "a spinner while it compacts", rows = { "✶ Compacting… (esc)" }, want = true },
  { name = "a spinner of several words", rows = { "✶ Fixing the failing tests… (3s · esc)" }, want = true },
  { name = "a spinner of several words with no detail", rows = { "✢ Reading the files…" }, want = true },
  { name = "a … only inside the detail", rows = { "✻ Brewed for 1s (see the files…)" }, want = false },
  {
    name = "a spinner above a tip",
    rows = { "✽ Nucleating… (11s)", "  ⎿  Tip: Use /config to change your default permission", "     Mode)", "" },
    want = true,
  },
  { name = "a finished turn's row", rows = { "✻ Churned for 4s · done 8:50 PM" }, want = false },
  { name = "a finished turn's short row", rows = { "✻ Brewed for 1s" }, want = false },
  { name = "a spinner above output", rows = { "· Wrangling…", "⏺ Done." }, want = false },
  { name = "a spinner above a prompt", rows = { "· Wrangling…", "❯ hello" }, want = false },
  { name = "an interrupted reply", rows = { "∷ Interrupted · What should Claude do instead?", "" }, want = false },
  { name = "a word with … not after a glyph", rows = { "Nucleating…" }, want = false },
  { name = "nothing above the box", rows = {}, want = false },
  { name = "the hint in the footer", rows = {}, footer = { "  ⏸ manual mode on · esc to interrupt" }, want = true },
  {
    name = "a footer without the hint",
    rows = {},
    footer = { "  ⏸ manual mode on · ? for shortcuts" },
    want = false,
  },
  {
    name = "the hint wrapped onto the next footer row",
    rows = {},
    footer = { "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to", "  interrupt" },
    want = true,
  },
  {
    name = "the hint after a footer row",
    rows = {},
    footer = { "  ⏵⏵ auto mode on · 1 shell", "  esc to interrupt" },
    want = true,
  },
  { name = "no footer row: can't tell", rows = { "⏺ Done." }, footer = {}, want = nil },
  { name = "only blank footer rows: can't tell", rows = { "⏺ Done." }, footer = { "", "" }, want = nil },
  { name = "a spinner and no footer row", rows = { "· Wrangling…" }, footer = {}, want = true },
  {
    name = "the slash-command menu below the box: can't tell",
    rows = { "⏺ Done." },
    prompt = "❯ /c",
    footer = { "  ❯ /clear      Start a new session", "    /compact    Clear the history" },
    want = nil,
  },
  {
    name = "the menu's other entries only: can't tell",
    rows = { "⏺ Done." },
    footer = { "  /config    Open settings" },
    want = nil,
  },
  {
    name = "the file picker below the box: can't tell",
    rows = { "⏺ Done." },
    footer = { "  @ a.lua", "    b/a.txt" },
    want = nil,
  },
  {
    name = "the slash-command menu above the box: can't tell",
    rows = { "  ❯ /copy      Copy the last response", "    /config    Open settings" },
    want = nil,
  },
  {
    name = "an aliased command in the menu: can't tell",
    rows = { "⏺ Done." },
    footer = { "    /usage (cost)               Show session cost" },
    want = nil,
  },
  {
    name = "a status line starting with a path, idle",
    rows = { "⏺ Done." },
    footer = { "  /Users/me/proj ❯ main", "  ⏸ manual mode on · ? for shortcuts" },
    want = false,
  },
  {
    name = "an indented status line starting with a path, idle",
    rows = { "⏺ Done." },
    footer = { "  /Users/me/proj  main  Opus" },
    want = false,
  },
  {
    name = "a status line of a command and its argument, idle",
    rows = { "⏺ Done." },
    footer = { "  /tmp ❯ main" },
    want = false,
  },
  {
    name = "a footer cut to the width through the hint: can't tell",
    rows = {},
    footer = { "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to i…" },
    want = nil,
  },
  {
    name = "a spinner above a cut footer",
    rows = { "· Wrangling…" },
    footer = { "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to i…" },
    want = true,
  },
  {
    name = "a path in the output above the box",
    rows = { "⏺ Wrote", "  /tmp/a.lua", "  @ b" },
    want = false,
  },
  {
    name = "the hint below the menu",
    rows = {},
    prompt = "❯ /c",
    footer = { "  ❯ /clear   Start", "  esc to interrupt" },
    want = true,
  },
  { name = "a spinner above a box cut off at the bottom", rows = { "· Wrangling…" }, cut = true, want = true },
  { name = "a box cut off at the bottom: can't tell", rows = { "⏺ Done." }, cut = true, want = nil },
  {
    name = "the hint typed into a box cut off at the bottom",
    rows = {},
    cut = true,
    input = { "  esc to interrupt" },
    want = nil,
  },
}

for _, case in ipairs(busy_cases) do
  T["busy()"][case.name] = function()
    local screen = require("duet.agents.claude.screen")
    local lines = vim.list_extend(vim.list_slice(case.rows), { RULE, case.prompt or "❯ " })
    vim.list_extend(lines, case.input or {})
    if not case.cut then
      lines[#lines + 1] = RULE
      vim.list_extend(lines, case.footer or { "  ⏸ manual mode on · ? for shortcuts" })
    end
    local parsed = screen.parse(lines)
    eq(parsed.box ~= nil, true)
    eq(screen.busy(lines, parsed), case.want)
  end
end

T["busy()"]["is false without a box"] = function()
  local screen = require("duet.agents.claude.screen")
  local lines = { "· Wrangling…" }
  eq(screen.busy(lines, screen.parse(lines)), false)
end

return T
