-- Acceptance tests of the explain protocol (issue #343): the MCP prompt `explain`
-- through the real bridge, `:Duet explain [what]` sending the protocol to the agent (the
-- Claude-like fake, which has MCP; the generic fake, which has not), and the offer rule of the
-- system prompt.
--
-- Criterion 6 (Claude Code offers an explanation after a multi-file change, and
-- /duet:explain makes it call `explain`) needs the real CLI: see "Manual E2E" in
-- the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

-- The protocol as the plugin has it (the one source the prompt and the command use).
local PROTOCOL = dofile("lua/duet/review/explain/prompt.lua").text()

local T = MiniTest.new_set()

local claude_set, child = e.new_set({ claude = true })
T["with MCP"] = claude_set

claude_set["the prompt explain and its argument; prompts/get gives the protocol with the request"] = function()
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()

  -- Claude Code has the protocol as a skill, so its session's listing leaves the prompt out
  -- (#441: tests/e2e/test_prompt_skills.lua); the broker's own listing has it.
  bridge:request(1, "prompts/list")
  for _, prompt in ipairs(bridge:wait_response(1).result.prompts) do
    eq(prompt.name ~= "explain", true)
  end
  local listed = {}
  for _, prompt in ipairs(child.lua_get("require('duet.broker').list_prompts()")) do
    listed[prompt.name] = prompt.arguments or {}
  end
  eq(listed.explain, {
    {
      name = "what",
      description = 'What to present, e.g. "the last commit" or "PR 123" (default: the uncommitted changes).',
      required = false,
    },
  })

  bridge:request(2, "prompts/get", { name = "explain", arguments = { what = "the last commit" } })
  eq(bridge:wait_response(2).result.messages, {
    { role = "user", content = { type = "text", text = PROTOCOL .. "\n\nPresent: the last commit" } },
  })
  bridge:request(3, "prompts/get", { name = "explain" })
  eq(bridge:wait_response(3).result.messages[1].content.text, PROTOCOL .. "\n\nPresent: the uncommitted changes")
  bridge:assert_clean()
end

-- Issue #547: the tool's own text says where each part is shown and how long it should be.
claude_set["tools/list: the explain tool says where its overview, summary, title and body show, and how to use markdown"] = function()
  e.open_claude(child)
  local bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
  bridge:request(1, "tools/list")
  local tool
  for _, t in ipairs(bridge:wait_response(1).result.tools) do
    if t.name == "explain" then
      tool = t
    end
    -- No tool walkthrough, and no word of it in a description or schema the agent reads.
    eq({ t.name, vim.json.encode(t):lower():find("walkthrough", 1, true) }, { t.name, nil })
  end
  assert(tool, "explain is not listed")
  local props = tool.inputSchema.properties
  local group = props.groups.items.properties
  local step = group.steps.items.properties
  local function has(text, needle)
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, true })
  end
  has(tool.description, "an `overview` (opened first as a page in the diff area, in place of a file")
  has(
    tool.description,
    "a note shown under the step's title in the diff (on its page for a text-only step, in the panel for a step on "
      .. "a whole file): 1 to 3 sentences of prose"
  )
  -- Pages: the overview and text-only steps, one before or after any step to explain a concept (#747).
  has(
    tool.description,
    "The overview and a text-only step open as a page in the diff area, in place of a file: markdown, "
      .. "with each Mermaid diagram drawn "
      .. "in place, next to the text it supports."
  )
  -- Anywhere in the tour, between groups too (#783).
  has(
    tool.description,
    "A text-only step is a page that can stand anywhere in the tour: before or after any step, the first and the "
      .. "last included, at the start or the end of a group, or between two groups, as a group of its own whose "
      .. "steps are all text-only."
  )
  has(tool.description, "Before a step, a concept the reader needs to follow its code; after steps, what they did")
  has(
    tool.description,
    "Add one sparingly, only for a concept the notes cannot carry in 1 to 3 sentences (a protocol, a lifecycle, "
      .. "a data flow, an invariant across files), and never to repeat the notes or restate the diff."
  )
  -- A page takes any markdown (#783).
  has(
    tool.description,
    "A page (the overview, a text-only step) takes any markdown: headings, tables, lists, nested ones too, block "
      .. "quotes, fenced code blocks, and spans across lines."
  )
  -- The subset of virtual lines for every other text, a summary on a page too (#783).
  has(
    tool.description,
    "A note on code, a step on a whole file and a `summary` are drawn one line at a time: no headings or tables, a "
      .. "short list only for parallel points, each span on one line."
  )
  has(
    group.summary.description,
    "as in a note on code (one line at a time, on a text-only step's page too): no headings or tables, a short "
      .. "list only for parallel points, each span on one line."
  )
  has(
    tool.description,
    "Such a concept goes on a page where the reader needs it, not in the overview, which stays the big picture."
  )
  has(
    props.overview.description,
    "A concept that a step needs goes on a page (a text-only step) where the reader needs it instead: before or "
      .. "after any step, or between groups."
  )
  -- A page is not held to the 1 to 3 sentences of a note on code.
  has(
    tool.description,
    "A page's `body` (a text-only step) runs instead to the few short paragraphs its concept needs."
  )
  has(step.body.description, "on a page (a text-only step), the few short paragraphs its concept needs instead")
  has(
    step.file.description,
    "none: a text-only step, a page in the diff area, in place of a file, that explains a concept anywhere in the "
      .. "tour: before or after any step, or between groups, in a group of its own."
  )
  -- Markdown is drawn (#577): the style for every text.
  has(tool.description, "Markdown in `overview`, `summary` and `body` is drawn, its markers hidden: `code` for")
  has(tool.description, "`code` for identifiers, **bold** for the one thing to check")
  has(tool.description, "structure (headings, tables, lists) only where it helps the reader.")
  -- A diagram is a Mermaid fence, which a render plugin draws (#580).
  has(tool.description, "A diagram is a ```mermaid fenced block")
  has(tool.description, "preferably a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`")
  has(tool.description, "small (about a dozen nodes or participants at most, short labels")
  has(tool.description, "one per text, only on a page, where it may explain any concept, never in a note on code")
  has(tool.description, "right before the change it explains")
  has(props.overview.description, "opened first as a page in the diff area, in place of a file, in a few lines")
  has(
    props.overview.description,
    "as a page, it takes any markdown (headings, tables, lists, nested ones too, block quotes, fenced code blocks, "
      .. "spans across lines), structure only where it helps the reader."
  )
  has(props.overview.description, "what you verified and how")
  has(props.overview.description, "Markdown is drawn, its markers hidden, with the style of `body`")
  has(props.overview.description, "A diagram, drawn in place, may explain any concept: a small ```mermaid fenced block")
  has(
    props.overview.description,
    "a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`, one per text"
  )
  has(group.summary.description, "Shown above the group's first step, in a line or two")
  has(group.summary.description, "the rule its steps are ordered by")
  has(step.title.description, "One line, shown in the panel and above the step's first line")
  has(step.title.description, "stands alone")
  has(step.body.description, "shown under the step's title in the diff")
  has(step.body.description, "1 to 3 sentences")
  has(step.body.description, "no restating of the diff")
  has(step.body.description, "on its page for a text-only step, in the panel for a step on a whole file")
  has(step.body.description, "A diagram only on a page (a text-only step), where it may explain any concept")
  has(
    step.body.description,
    "a small ```mermaid fenced block, a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`"
  )
  has(step.body.description, "never in a note on code")
  has(step.body.description, "Markdown is drawn, its markers hidden: `code` for")
  has(step.body.description, "structure only where it helps the reader")
  has(step.body.description, "`code` for identifiers (a function, a field, an option)")
  has(step.body.description, "**bold** for the one thing the reader must check")
  has(step.body.description, "a note with several bold phrases has none")
  has(step.body.description, "naming an identifier is not quoting")
  -- On a page any markdown, on code the subset (#783).
  has(
    step.body.description,
    "On a page (a text-only step), any markdown: headings, tables, lists, nested ones too, block quotes, fenced "
      .. "code blocks, spans across lines."
  )
  has(
    step.body.description,
    "A note on code or on a whole file is drawn one line at a time: no headings or tables, a short list only when "
      .. "the note has parallel points, each span on one line."
  )
  has(tool.description, "**bold** for the one thing to check (a few words; a note with several bold phrases has none)")
  -- The guidance of #547 that forbade it is gone.
  for _, text in ipairs({
    tool.description,
    props.overview.description,
    group.summary.description,
    step.body.description,
  }) do
    -- ... and so is "a markdown diagram" (#580: a Mermaid fence instead).
    -- ... and so are a diagram only for a change of flow and the overview in the panel (#747: pages).
    for _, needle in ipairs({
      "plain prose",
      "no markdown",
      "No markdown",
      "markdown diagram",
      "control or data flow changes",
      "in the panel,",
      "(shown in the panel",
      "step without `line`",
      -- Tables were ruled out everywhere before pages became markdown buffers.
      "no tables",
      "is highlighted",
      -- A page was held to the subset: markdown sparingly, short headings, small tables (#783).
      "use it sparingly",
      "sparingly:",
      "short heading",
      "small table",
      "next to the step that needs it",
    }) do
      eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, false })
    end
  end
  -- Guidance only: the body's schema sets no length (#547: no validation added).
  eq(
    { step.body.maxLength, step.body.type, tool.inputSchema.required },
    { nil, "string", { "title", "overview", "groups" } }
  )
  bridge:assert_clean()
end

claude_set[":Duet explain the last commit sends one prompt: the protocol and the request"] = function()
  e.open_claude(child)
  e.cmd(child, "Duet explain the last commit")
  eq(e.wait_for_prompts(child, 1), { PROTOCOL .. "\n\nPresent: the last commit" })
  -- With !, it is only pasted: the input box holds it, nothing more is submitted.
  e.cmd(child, "Duet! explain this branch")
  e.wait_for_terminal(child, "Pasted text")
  eq(#e.prompts(child), 1)
  -- Completion offers the usual requests.
  eq(child.fn.getcompletion("Duet explain this", "cmdline"), { "this branch" })
  eq(child.fn.getcompletion("Duet explain the l", "cmdline"), { "last commit" })
  -- The old name is gone: an unknown subcommand, nothing sent, not completed.
  e.cmd(child, "Duet walkthrough the last commit")
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("[duet] unknown subcommand 'walkthrough'. Available: ", 1, true), 1)
  eq(vim.tbl_contains(child.fn.getcompletion("Duet ", "cmdline"), "walkthrough"), false)
  eq(vim.tbl_contains(child.fn.getcompletion("Duet ", "cmdline"), "explain"), true)
  eq(#e.prompts(child), 1)
end

claude_set[":Duet explain PR 123 sends the protocol, its pull-request steps among them, with the request"] = function()
  e.open_claude(child)
  e.cmd(child, "Duet explain PR 123")
  local prompt = e.wait_for_prompts(child, 1)[1]
  eq(prompt, PROTOCOL .. "\n\nPresent: PR 123")
  for _, needle in ipairs({ "`gh pr view`", "refs/duet/", "`<base>...<head>`", "`untracked` false", "`read_only` true" }) do
    eq({ needle, prompt:find(needle, 1, true) ~= nil }, { needle, true })
  end
  -- Completion offers a pull request's shape.
  eq(child.fn.getcompletion("Duet explain P", "cmdline"), { "PR " })
  -- The command that asked for a PR review is gone.
  e.cmd(child, "Duet review-pr PR 123")
  local notes = e.notes(child)
  eq(notes[#notes].msg:find("[duet] unknown subcommand 'review-pr'. Available: ", 1, true), 1)
  eq(vim.tbl_contains(child.fn.getcompletion("Duet ", "cmdline"), "review-pr"), false)
  eq(#e.prompts(child), 1)
end

claude_set["the system prompt tells the agent to offer an explanation, never to open one unasked"] = function()
  e.open_claude(child)
  local info = e.wait_for_info(child)
  local prompt = info.args[vim.fn.index(info.args, "--append-system-prompt") + 2]
  -- It names the tool explain, never a walkthrough.
  eq(prompt:find("call `explain`", 1, true) ~= nil, true)
  eq(prompt:lower():find("walkthrough", 1, true), nil)
  eq(
    prompt:find(
      [[When you have finished a change to two or more files, end your reply with one line that offers an explanation, such as "Want me to explain these changes?"; never call `explain` unasked.]],
      1,
      true
    ) ~= nil,
    true
  )
  -- The notes may carry markdown (#577).
  eq(
    prompt:find("markdown, which duet draws: `code` for identifiers, **bold** for the one thing to check;", 1, true)
      ~= nil,
    true
  )
  -- Pages, one before or after any step to explain a concept, and diagrams on them (#580, #747).
  for _, needle in ipairs({
    -- A page takes any markdown; the other texts keep the subset (#783).
    "on a page any markdown, headings, tables, nested lists, block quotes, fenced code and spans across lines, "
      .. "structure only where it helps;",
    "in a note on code and every group `summary`, no headings or tables, each span on one line)",
    "on a page, the few short paragraphs its concept needs;",
    "never repeating the notes or the diff, where the reader needs it rather than in the overview.",
    "The overview and a text-only step open as a page in the diff area, in place of a file: markdown with "
      .. "Mermaid diagrams drawn in place.",
    -- Anywhere in the tour, between groups too (#783).
    "A text-only step can stand anywhere in the tour: before or after any step, the first and the last included, "
      .. "at the start or the end of a group, or between groups, as a group of its own text-only steps. Before a "
      .. "step, a concept the reader needs to follow its code; after steps, what they did together.",
    "Add one sparingly, only for a concept the notes cannot carry in 1 to 3 sentences (a protocol, a lifecycle, a "
      .. "data flow, an invariant across files), never repeating the notes or the diff",
    "A Mermaid diagram (a small ```mermaid fenced block, a `flowchart` with a direction or a `sequenceDiagram`) "
      .. "may explain any concept on a page, next to the text it supports; never in a note on code.",
  }) do
    eq({ needle, prompt:find(needle, 1, true) ~= nil }, { needle, true })
  end
  for _, needle in ipairs({
    "control or data flow changes",
    "in the panel",
    "sparingly:",
    "short headings",
    "small tables",
    "next to the step that needs it",
  }) do
    eq({ needle, prompt:find(needle, 1, true) ~= nil }, { needle, false })
  end
end

local plain_set, plain = e.new_set()
T["without MCP"] = plain_set

plain_set[":Duet explain fails for an agent without MCP, and sends nothing"] = function()
  e.cmd(plain, "Duet explain the last commit")
  local notes = e.notes(plain)
  eq(notes[#notes].msg, "[duet] explain: fake cannot show an explanation: duet gives it no MCP tools")
  eq(notes[#notes].level, vim.log.levels.ERROR)
  -- No agent was started for it.
  eq(e.session(plain), nil)
end

return T
