-- Unit tests of duet.review.review_pr (issue #397): the review-pr protocol, its prompt and skill,
-- and that the MCP prompt and :Duet review-pr both give that one text.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["prompt()"] = MiniTest.new_set({
  parametrize = {
    { "a PR", "Review: PR 42", "PR 42" },
    { "a URL", "Review: https://example.com/o/r/pull/7", "https://example.com/o/r/pull/7" },
    { "trimmed", "Review: branch feat/x", "  branch feat/x \n" },
    { "blank", "Review: the current branch against the default one", "  " },
    { "none", "Review: the current branch against the default one" },
  },
})

T["prompt()"]["is the protocol, a blank line and the request"] = function(_, request, what)
  local got = child.lua(
    [[
    local p = require("duet.review.review_pr")
    return { p.text(), p.prompt(...) }
  ]],
    { what }
  )
  eq(got[2], got[1] .. "\n\n" .. request)
end

T["skill() is the protocol and what to review when the request names nothing"] = function()
  local got = child.lua([[
    local p = require("duet.review.review_pr")
    return { p.text(), p.skill() }
  ]])
  eq(
    got[2],
    got[1] .. "\n\nReview what I asked about; when I named nothing, the current branch against the default one."
  )
end

T["text() holds every rule of the protocol"] = MiniTest.new_set({
  parametrize = {
    { "the tools, by name", "MCP tools `walkthrough`, `show` and `review_document` of the `duet` server" },
    { "the base's remote ref", "use its remote ref (e.g. `origin/main`)" },
    { "line comments", "each comment on its line (`gh api`" },
    { "the head in a ref of its own", "into a ref of its own" },
    { "never FETCH_HEAD", "never FETCH_HEAD" },
    { "verifies the head's version", "read the head's version (`git show <head>:<path>`)" },
    { "tests in a worktree at the head", "run tests only in a separate worktree at the head" },
    { "removed lines on LEFT", "`(-)` on LEFT, a range with `start_line`" },
    { "unplaceable comments in the summary", "what cannot sit on a line of the diff goes into the summary" },
    { "never edits", "never edit it" },
    { "a checklist to copy", "Copy this checklist" },
    { "resolves a PR, a URL, a branch or nothing", 'names a PR ("PR 123", a URL), a branch, or nothing' },
    { "gh when present, else git", "else use git alone" },
    { "fetches without a checkout", "fetch its head, without checking it out" },
    { "the merge-base range", "merge-base range `<base>...<head>`" },
    { "stops when it cannot resolve", "stop and tell me why" },
    { "the stated intent", "state what the PR claims to do" },
    { "cheap signals first", "cheap signals first" },
    { "scales the effort", "a trivial PR gets one group and no subagents" },
    { "the high-risk areas", "security (auth, input, crypto), concurrency" },
    { "a do-not-flag list", "Do not flag: what the PR did not introduce" },
    { "one verifier per concern", "one subagent per concern, in parallel" },
    { "verifies inline without subagents", "inline only when you cannot spawn subagents" },
    { "every hunk in a step", "Every changed hunk belongs to a step" },
    { "a short overview", "`overview`, a few short lines" },
    { "asks when there are no annotations", "When I leave no annotations, ask me whether to draft" },
    { "a neutral brief", 'a neutral question ("what does X do when Y?"), never your claim' },
    { "evidence", "evidence (file:line, a trace, or a test it ran)" },
    { "drops what is not confirmed", "Drop every concern the evidence does not confirm" },
    { "purpose review", '`purpose` "review"' },
    { "the range as base, no untracked", "`base` the merge-base range and `untracked` false" },
    { "the tally", '"N concerns checked, M kept"' },
    { "ordered by risk", "Groups ordered by risk, the riskiest first" },
    { "tests next to their code", "tests next to the code they cover" },
    { "concerns as focus steps", 'about 5 at most, is a step at its range with `attention` "focus"' },
    { "concerns first", "Concerns come first in" },
    { "a last skim group", 'Last, a group with `attention` "skim"' },
    { "whole-file steps", "whole-file step (`file`, no `line`)" },
    { "the skim group can be skipped", "I can skip it by marking the group reviewed" },
    { "questions answered with show", "answer my questions (`??`) with the `show` tool" },
    { "verify on request", "verify it as in step 4" },
    { "the draft", "Open the draft with the `review_document` tool" },
    { "posting only after approval", "revise it until I approve it. Then post it as one review with `gh`" },
    { "comments only", "as comments only (never approve or request changes)" },
    { "without gh or a PR", "without `gh` or a PR, stop at the" },
    -- The note form and unmodified code, as the walkthrough protocol has them (#547).
    { "a group's summary and its order", "what the group is for and the rule its steps are ordered by" },
    { "a title that stands alone", "a `title` that states what the chunk does and stands alone" },
    { "the note under the title", "a note (`body`, shown under the title in the diff; in the panel for a step" },
    { "short notes", "1 to 3 sentences of prose" },
    { "why first", "what the chunk does and why first" },
    { "no restating", "no restating of the diff, nothing the diff does not contain" },
    { "an inferred reason", "when you only infer a reason, say so" },
    { "no code quoted", "No code quoted from its lines" },
    -- Markdown, sparingly, as the walkthrough protocol has it (#577).
    { "markdown drawn, sparingly", "is drawn, its markers hidden: use it sparingly" },
    { "code for identifiers", "`code` for identifiers (a function, a field, an option; naming one is not quoting" },
    { "bold a few words", "a few words rather than a sentence" },
    { "no headings or tables", "no headings or tables, each span on one line" },
    { "bold for what to check", "**bold** for the one thing the reader must check" },
    { "one bold", "a note with several bold phrases has none" },
    { "short lists", "a short list only for parallel points" },
    -- Diagrams as the walkthrough protocol has them (#580): Mermaid, small, only when the flow changes.
    {
      "diagrams when the flow changes",
      "A diagram only when the control or data flow changes, only in the overview or a text-only step",
    },
    { "diagrams as mermaid fences", "a small ```mermaid fenced block (about a dozen nodes or participants at most" },
    {
      "flowchart or sequence",
      "preferably a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`",
    },
    { "one diagram per text", "one diagram per text is the norm" },
    {
      "a concern's note",
      "a note of 1 to 3 sentences that gives, instead, what to check, the evidence and how sure you are",
    },
    { "uncertain concerns as questions", "word an uncertain concern as a question" },
    { "unmodified code", "code the PR leaves unchanged" },
    { "before the change it explains", "right before the change it explains" },
    { "what connects them", "a note that says what connects them" },
  },
})

T["text() holds every rule of the protocol"]["names"] = function(_, needle)
  local text = child.lua_get([[require("duet.review.review_pr").text()]])
  eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, true })
end

T["text() no longer forbids markdown in a note"] = function()
  -- #547 said "no markdown"; duet now draws it (#577).
  local text = child.lua_get([[require("duet.review.review_pr").text()]])
  for _, needle in ipairs({ "No markdown", "no markdown", "plain prose" }) do
    eq({ needle, text:find(needle, 1, true) ~= nil }, { needle, false })
  end
end

T["its diagram rule agrees with the walkthrough protocol's"] = function()
  -- #580: one rule in both texts, not a second one.
  local texts = child.lua_get([[{
    require("duet.review.review_pr").text(),
    require("duet.review.walkthrough.prompt").text(),
  }]])
  for _, needle in ipairs({
    "only when the control or data flow changes",
    "```mermaid fenced block",
    "preferably a `flowchart` with a direction (e.g. `flowchart LR`) or a `sequenceDiagram`",
    "about a dozen nodes or participants at most, short labels",
    "one diagram per text is the norm",
  }) do
    eq({ needle, texts[1]:find(needle, 1, true) ~= nil, texts[2]:find(needle, 1, true) ~= nil }, { needle, true, true })
  end
  eq(texts[1]:find("markdown diagram", 1, true), nil)
end

T["the MCP prompt and :Duet review-pr send the one protocol text"] = function()
  local got = child.lua([[
    local p = require("duet.review.review_pr")
    local broker = require("duet.broker")
    local sent = {}
    _G.h.fake_agent({ name = "mcp", cmd = { "true" }, capabilities = { mcp = true, plan_hook = false, system_prompt = false } })
    require("duet").setup({ agent = "mcp" })
    package.loaded["duet.send"] = {
      send = function(text, opts)
        sent[#sent + 1] = { text, opts.submit }
        return true
      end,
    }
    vim.cmd("Duet review-pr PR 42")
    vim.cmd("Duet! review-pr")
    return {
      prompt = broker.get_prompt("review-pr", { what = "PR 42" }),
      default = broker.get_prompt("review-pr", vim.NIL),
      sent = sent,
      want = p.prompt("PR 42"),
      want_default = p.prompt(),
    }
  ]])
  eq(got.prompt, got.want)
  eq(got.default, got.want_default)
  eq(got.sent, { { got.want, true }, { got.want_default, false } })
end

T["the protocol is written in one place"] = function()
  -- A sentence of the protocol appears in no other file of the plugin.
  local hits = vim.fn.systemlist({
    "git",
    "grep",
    "--untracked",
    "-l",
    "Drop every concern the evidence does not confirm",
    "--",
    "lua",
    "bridge",
    "plugin",
  })
  eq(hits, { "lua/duet/review/review_pr.lua" })
end

T["complete()"] = MiniTest.new_set({
  parametrize = {
    { "nothing typed", "", {}, { "the current branch against the default one", "PR ", "branch " } },
    { "a first letter", "P", {}, { "PR " } },
    { "the next word", "c", { "the" }, { "current branch against the default one" } },
    { "after a full word", "", { "the" }, { "current branch against the default one" } },
    { "no match", "x", {}, {} },
    { "past a request", "4", { "PR" }, {} },
  },
})

T["complete()"]["offers the requests, from the word being completed"] = function(_, arglead, args, want)
  eq(child.lua("return require('duet.review.review_pr').complete(...)", { arglead, args }), want)
end

return T
