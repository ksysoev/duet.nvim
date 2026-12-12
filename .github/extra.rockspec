-- The description of every duet.nvim rockspec (#618). The release workflow (.github/workflows/release.yml)
-- passes this file to luarocks-tag-release as its `template`, and Lux merges it over the rockspec the action
-- generates. Lux takes `description` as a whole (v0.55.3: the template's table replaces the generated one),
-- so summary, license and homepage are here too: keep the summary equal to the GitHub repo's description and
-- the homepage to its website. Never set `version` or `source` here: the action generates them.
--
-- luarocks.org fills a module's page from the first rockspec uploaded only, and never updates it from later
-- ones. A change to the text below reaches https://luarocks.org/modules/ksysoev/duet.nvim only by hand: paste
-- `detailed` (and the labels) into the module's Edit form there. This file is the source of truth for both.
--
-- `detailed` is plain text: luarocks.org renders blank lines as paragraphs and does not parse markdown.
--
-- Lux ignores a `description` it cannot read (a bad URL, a wrong type) and keeps the generated one, without
-- failing: after a change here, read the rockspec the Rock (test mode) job prints ("Generate rockspec" step),
-- not only its status.
description = {
	summary = "Pair with AI coding agents in Neovim: agent terminal, context sharing, file links, and revdiff-style diff & plan review that flows back to the agent.",
	detailed = [[
duet.nvim pairs you with your AI coding agent in Neovim: review its changes line by line, and let it drive your editor.

It runs the agent CLI (Claude Code or Codex CLI) in a Neovim terminal, gives the agent an MCP server to work in your editor, and adds a review loop whose annotations go back to the agent in the revdiff format.

Features:
- Agent terminal: send files, selections, diagnostics and prompt templates to the agent; file references in its output open with gf or a click.
- The agent drives the editor: it opens files at lines, shows documents in buffers and reads what you are looking at.
- Review loop: annotate the agent's diffs and documents line by line, then hand your notes back with q.
- Walkthrough: the agent walks you through its change step by step, with Mermaid diagrams.
- PR review: walk through anyone's pull request, ordered by risk; a draft PR review is posted only once you approve it.
- Plan review: annotate Claude Code's plan before it starts work.

Requirements: Neovim 0.11 or later, git, and Claude Code or Codex CLI. No other plugins.

Install with rocks.nvim: :Rocks install duet.nvim
Then run :Duet to open the agent, and see :help duet.

Documentation: https://ksysoev.github.io/duet.nvim/
Source and issues: https://github.com/ksysoev/duet.nvim]],
	license = "MIT",
	homepage = "https://ksysoev.github.io/duet.nvim/",
	issues_url = "https://github.com/ksysoev/duet.nvim/issues",
	maintainer = "Kirill Sysoev <k.sysoev@me.com>",
	labels = { "neovim", "ai", "code-review" },
}
