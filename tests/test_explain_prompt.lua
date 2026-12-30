-- Unit tests of duet.review.explain.prompt (issue #343): the explain protocol, its
-- prompt, and that the MCP prompt and :Duet explain both give that one text.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["prompt()"] = MiniTest.new_set({
  parametrize = {
    { "a request", "Present: the last commit", "the last commit" },
    { "trimmed", "Present: this branch", "  this branch \n" },
    { "blank", "Present: the uncommitted changes", "  " },
    { "none", "Present: the uncommitted changes" },
  },
})

T["prompt()"]["is the protocol, a blank line and the request"] = function(_, request, what)
  local got = child.lua(
    [[
    local p = require("duet.review.explain.prompt")
    return { p.text(), p.prompt(...) }
  ]],
    { what }
  )
  eq(got[2], got[1] .. "\n\n" .. request)
end

T["text() holds every rule of the protocol"] = function()
  local text = child.lua_get([[require("duet.review.explain.prompt").text()]])
  for _, needle in ipairs({
    "Read the diff first",
    "never from memory",
    "Overview",
    "one concern each",
    'a last group marked `attention` "skim"',
    'with a `reason` (e.g. "generated"',
    "a short `reason` (a few words on why it needs care",
    "as early as what it depends on allows",
    "tests next to the code they cover",
    "the rule its steps are ordered by",
    "shown above its first step",
    "what you verified and how",
    "a specific statement of what the chunk does that stands alone",
    "the note shown under the title in the diff",
    "1 to 3 sentences",
    "First what this chunk does and why it is needed",
    "stays one sentence",
    "No code quoted from the lines it points at",
    -- Markdown, drawn (#577): the style for every text.
    "1 to 3 sentences of prose",
    "is drawn, its markers hidden.",
    "`code` for identifiers (a function, a field, an option)",
    "**bold** for the one thing the reader must check",
    "rarely needed",
    "a note with several bold phrases has none",
    "naming an identifier is not quoting",
    "a few words rather than a sentence",
    "Add structure (headings, tables, lists) only where it helps the reader.",
    -- A page takes any markdown (#783), a table drawn by a render plugin (never wrapped).
    "A page (the overview, a text-only step) takes any markdown: headings, tables",
    "else they are shown as written, never wrapped",
    "lists, nested ones too, block quotes, fenced code blocks, and spans across lines.",
    -- The subset of virtual lines for every other text, a summary on a page too (#783).
    "Every other text is drawn one line at a time: a note on code, the note of a step on a whole file and "
      .. "every group's `summary` (on a page too",
    "There, no headings or tables, a short list only when a note has parallel points, and each span on one line.",
    "on its page for a text-only step, in the panel for a step on a whole file, `file` without `line`",
    "group related changes together above all",
    "Do not restate the diff line by line",
    "claim anything the diff does not contain",
    "when you only infer it, say so",
    "without saying what you ran",
    "praise the change",
    "right before the change it explains",
    "a note that says what connects them",
    "only where it explains a change",
    "a step on a file outside the diff",
    "new side only",
    -- Pages: the overview and text-only steps, anywhere in the tour (#747, #783), added sparingly.
    "Overview (`overview`, opened first as a page in the diff area, in place of a file)",
    "the overview and every text-only step (no `file`) open as a page in the diff area, in place of a file",
    "each Mermaid diagram drawn in place, so a diagram goes next to the text it supports",
    "A text-only step is a page that can stand anywhere in the tour",
    "before or after any step, the first and the last included, at the start or the end of a group, or "
      .. "between two groups, as a group of its own whose steps are all text-only.",
    "Before a step, a concept the reader needs to follow its code",
    "after steps, what they did together",
    "a concept the notes cannot carry in 1 to 3 sentences (a protocol, a lifecycle, a data flow, an "
      .. "invariant across files)",
    "and sparingly",
    "A page neither repeats the notes nor restates the diff",
    "a trivial change needs none",
    "Such a concept goes on a page where the reader needs it, not in the overview, which stays the big "
      .. "picture in a few lines.",
    "A page (a text-only step, item 7) is not held to 1 to 3 sentences: it runs to the few short paragraphs its "
      .. "concept needs",
    -- Diagrams as Mermaid fences, which a render plugin draws (#580), for any concept on a page (#747).
    "one may explain any concept on a page (the overview or a text-only step)",
    "A diagram is a ```mermaid fenced block",
    "preferably a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`",
    "Keep it small (about a dozen nodes or participants at most, short labels)",
    "one diagram per text is the norm",
    "never in a note on code",
    "Call `explain` on the diff you present",
    '`base` "HEAD~1" for the last commit',
    "`staged` for the staged ones",
    "with `show`",
  }) do
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, true })
  end
end

T["text() no longer asks for long notes or diagrams in them"] = function()
  local text = child.lua_get([[require("duet.review.explain.prompt").text()]])
  -- The old rules: long bodies, tests first, a diagram in any body; and no markdown in a note
  -- (#547), which duet now draws (#577); a diagram as any markdown fence (#580: a Mermaid one).
  for _, needle in ipairs({
    "2 to 5 sentences",
    "Tests come first",
    "in a body only when",
    "No markdown",
    "no markdown",
    "plain prose",
    "markdown diagram",
    "inside a fenced block (```)",
    -- A diagram only for a change of flow, and the overview in the panel (#747: pages).
    "control or data flow changes",
    "in the panel)",
    "shown in the panel",
    "a step without `line`)",
    "Headings and tables",
    -- Tables were ruled out everywhere before pages became markdown buffers.
    "so leave them out",
    "A short heading is highlighted",
    -- A page was held to the subset: markdown sparingly, short headings, small tables, one-line spans (#783).
    "use it sparingly",
    "a short heading may split",
    "a small table",
    "Keep each span on one line",
    "next to the step that needs it",
  }) do
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, false })
  end
end

T["the MCP prompt and :Duet explain send the one protocol text"] = function()
  local got = child.lua([[
    local p = require("duet.review.explain.prompt")
    local broker = require("duet.broker")
    local sent = {}
    _G.h.fake_agent({ name = "mcp", cmd = { "true" }, capabilities = { mcp = true, plan_hook = false, system_prompt = false } })
    require("duet").setup({ agent = "mcp" })
    package.loaded["duet.send"] = {
      send = function(text)
        sent[#sent + 1] = text
        return true
      end,
    }
    vim.cmd("Duet explain the last commit")
    return {
      prompt = broker.get_prompt("explain", { what = "the last commit" }),
      default = broker.get_prompt("explain", vim.NIL),
      sent = sent,
      want = p.prompt("the last commit"),
      want_default = p.prompt(),
    }
  ]])
  eq(got.prompt, got.want)
  eq(got.default, got.want_default)
  eq(got.sent, { got.want })
end

T["the protocol is written in one place"] = function()
  -- A sentence of the protocol appears in no other file of the plugin.
  local hits = vim.fn.systemlist({
    "git",
    "grep",
    "--untracked",
    "-l",
    "Put the core or riskiest group",
    "--",
    "lua",
    "bridge",
    "plugin",
  })
  eq(hits, { "lua/duet/review/explain/prompt.lua" })
end

T["complete() offers the usual requests, from the word being completed"] = function()
  local got = child.lua([[
    local p = require("duet.review.explain.prompt")
    return {
      p.complete("th", {}),
      p.complete("this", {}),
      p.complete("l", { "the" }),
      p.complete("", { "the" }),
      p.complete("x", { "the" }),
      p.complete("P", {}),
      p.complete("", {}),
    }
  ]])
  eq(got, {
    { "the uncommitted changes", "the staged changes", "the last commit", "this branch" },
    { "this branch" },
    { "last commit" },
    { "uncommitted changes", "staged changes", "last commit" },
    {},
    { "PR " },
    { "the uncommitted changes", "the staged changes", "the last commit", "this branch", "PR " },
  })
end

T["text() has the steps of a pull request, read-only"] = function()
  local text = child.lua_get([[require("duet.review.explain.prompt").text()]])
  for _, needle in ipairs({
    "`gh pr view`",
    "refs/duet/",
    "never FETCH_HEAD",
    "`<base>...<head>`",
    "`untracked` false",
    "`read_only` true",
    "never edit the code and never post anything",
    -- The worktree does not hold the PR: ranges and notes come from the head's version.
    "`git show <head>:<path>`",
    "`git worktree add`",
    -- Not for the user's own changes, whose change requests the agent applies.
    "never for my own changes",
    -- What it created for the PR goes at the end (also after a stop), and nothing else.
    "When you are done (my annotations answered, or you stopped)",
    "remove what you created for the pull request, and only that",
    "`git worktree remove --force <dir>`",
    "`git update-ref -d refs/duet/pr-123`",
  }) do
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, true })
  end
  for _, word in ipairs({ "purpose", "review_document", "draft" }) do
    eq({ word, text:find(word, 1, true) }, { word, nil })
  end
end

return T
