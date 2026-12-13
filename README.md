# duet.nvim

<!-- landing: skip -->

[![CI](https://github.com/ksysoev/duet.nvim/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/ksysoev/duet.nvim/actions/workflows/ci.yml?query=branch%3Amain)
[![codecov](https://codecov.io/gh/ksysoev/duet.nvim/graph/badge.svg)](https://codecov.io/gh/ksysoev/duet.nvim)
[![LuaRocks](https://img.shields.io/luarocks/v/ksysoev/duet.nvim?logo=lua&color=purple)](https://luarocks.org/modules/ksysoev/duet.nvim)
[![Release](https://img.shields.io/github/v/release/ksysoev/duet.nvim?sort=semver)](https://github.com/ksysoev/duet.nvim/releases)
[![Neovim](https://img.shields.io/badge/Neovim-0.11%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![License: MIT](https://img.shields.io/github/license/ksysoev/duet.nvim)](LICENSE)

<!-- landing: end -->

**Pair with your AI coding agent in Neovim: review its changes line by line, and let it drive your editor.**

<img width="1280" height="720" alt="duet: Claude walks the user through its change in a review tab: a Mermaid diagram of it in a float, each step marked in the diff with its note; a question is added on a step, handed back, and Claude answers it" src="https://ksysoev.github.io/duet.nvim/demo/walkthrough.gif" />

<sub>The clips are rendered on CI by replaying a recorded Claude Code session.</sub>

<!-- landing: skip -->

> **Early development.** It works day to day, but expect breaking changes. See the
> [architecture & roadmap](https://github.com/ksysoev/duet.nvim/issues/1).

**Documentation:** the manual is online at [ksysoev.github.io/duet.nvim](https://ksysoev.github.io/duet.nvim/), and
in Neovim as `:help duet`.

<!-- landing: end -->

duet runs your AI coding agent's CLI in a Neovim terminal, lets the agent drive the editor through an MCP server, and
adds a review loop: annotate diffs, documents and plans line by line, and hand the notes back to the agent in the
[revdiff](https://github.com/umputun/revdiff) annotation format. It is agent-agnostic; Claude Code, Codex CLI,
opencode, GitHub Copilot CLI, pi and Kiro CLI are built in.

## Features

### Walkthrough

Ask the agent to walk you through its change, or run `:Duet walkthrough`: the review tab lists its tour, the overview,
then groups of steps, each marked in the diff. A Mermaid diagram in the tour shows in a float over the diff (`gm`).
Step through with `]s` and `[s`, annotate as you go, and `q` hands your notes back.
[More in the manual](https://ksysoev.github.io/duet.nvim/commands.html#%3ADuet-walkthrough)

### Review loop

`:Duet review` opens the agent's changes in a diff tab: annotate lines, ranges or files, and `q` sends your notes to
the agent. The agent can ask for a review itself and wait for your annotations as the answer. `:Duet annotate`
annotates a document.
[More in the manual](https://ksysoev.github.io/duet.nvim/review.html#duet-review)

<details><summary>Watch the demo</summary>

<img width="1280" height="720" alt="duet: Claude asks for a review in Neovim, a line is annotated, Claude fixes it" src="https://ksysoev.github.io/duet.nvim/demo/review.gif" />

</details>

### Plan review

With Claude Code, a plan the agent wrote in plan mode opens as a review before it starts. Annotate its lines, and `q`
sends your notes back as its feedback: the agent stays in plan mode and revises the plan.
[More in the manual](https://ksysoev.github.io/duet.nvim/review.html#duet-plan)

<details><summary>Watch the demo</summary>

<img width="1280" height="720" alt="duet: Claude's plan opens as a review in Neovim, a line of it is annotated, and Claude revises the plan with the note" src="https://ksysoev.github.io/duet.nvim/demo/plan.gif" />

</details>

### PR review

`:Duet review-pr PR 123` has the agent walk you through a pull request, anyone's, ordered by risk: its concerns
checked first, the low-risk files last with reasons. Your annotations become a draft PR review, posted with `gh` only
once you approve it.
[More in the manual](https://ksysoev.github.io/duet.nvim/commands.html#%3ADuet-review-pr)

<details><summary>Watch the demo</summary>

<img width="1280" height="720" alt="duet: :Duet review-pr has Claude walk the user through a pull request ordered by risk; a step is annotated, and Claude drafts the PR review from the note for approval" src="https://ksysoev.github.io/duet.nvim/demo/review-pr.gif" />

</details>

### And more

- **Send context.** The agent CLI runs in a Neovim terminal (`:Duet` toggles it). `:Duet send` and `:Duet ask` send
  it text with placeholders such as `{file}`, `{selection}` and `{diagnostics}`, filled in from the editor.
  [Sending](https://ksysoev.github.io/duet.nvim/send.html#duet-send)
- **The agent drives your editor.** duet gives the agent an MCP server with tools for the editor: `open_file` shows a
  file at the lines it means, `show` puts a document or file in a buffer, and `get_context` reads what you are looking
  at. [Tools](https://ksysoev.github.io/duet.nvim/agents.html#duet-tools)

## Requirements

- Neovim >= 0.11 (no other plugin is required)
- `git`, for reviews
- An agent CLI: [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`, the default),
  [Codex CLI](https://github.com/openai/codex) (`codex`), [opencode](https://opencode.ai) (`opencode`),
  [GitHub Copilot CLI](https://github.com/github/copilot-cli) (`copilot`),
  [pi](https://github.com/earendil-works/pi) (`pi`, 0.99 or later) or
  [Kiro CLI](https://kiro.dev/docs/cli/) (`kiro-cli`, 3.0 or later)
- A [Nerd Font](https://www.nerdfonts.com) (v3), for duet's icons; to run without one, see `:help duet-requirements`

Optional:

- A Mermaid renderer, [mmdflux](https://github.com/kevinswiber/mmdflux) or
  [mermaid-ascii](https://github.com/AlexanderGrooff/mermaid-ascii) (or your own command, `diagrams.cmd`): draws a
  walkthrough's diagrams as text; without one they are shown as Mermaid source.
  [Diagrams](https://ksysoev.github.io/duet.nvim/diagrams.html#duet-diagrams)
- [`gh`](https://cli.github.com): `:Duet review-pr` reads the pull request and posts the draft review with it; without
  it the agent falls back to git and cannot post the review.
  [Reviewing a PR](https://ksysoev.github.io/duet.nvim/agents.html#duet-prompts-review-pr)
- [mini.icons](https://github.com/nvim-mini/mini.icons) or
  [nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons): file icons in the review's file panel; without
  one the panel has no icons. [review.icons](https://ksysoev.github.io/duet.nvim/config.html#duet-config-review-icons)

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "ksysoev/duet.nvim",
  cmd = "Duet",
  opts = {},
  keys = {
    { "<leader>aa", "<Plug>(duet-toggle)", desc = "Duet: toggle the agent" },
    { "<leader>ap", "<Plug>(duet-send)", desc = "Duet: prompt" },
    { "<leader>ap", "<Plug>(duet-send-selection)", mode = "x", desc = "Duet: prompt about the selection" },
    { "<leader>ar", "<Plug>(duet-review)", desc = "Duet: review" },
  },
}
```

With [rocks.nvim](https://github.com/lumen-oss/rocks.nvim), from [LuaRocks](https://luarocks.org):

```vim
:Rocks install duet.nvim
```

The full key set, LazyVim and other plugin managers: `:help duet-installation`. Under lazy.nvim, run `:Duet` (or
`:Lazy load duet.nvim`) before `:checkhealth duet`, which finds no check until duet has loaded.

## Quick start

In one of your git projects, with `claude` on your `PATH`:

1. `:Duet` opens the agent in a split on the right (in a new folder Claude Code first asks whether you trust it: choose
   "Yes, I trust this folder"). `<C-q>` leaves Terminal mode, and `:Duet` hides it and shows it again.
2. `:Duet send Explain {file}` sends it a reference to the file you were in.
3. Ask the agent for a change, in its terminal as usual.
4. `:Duet review` opens its changes in a review tab. On a line, `a` opens an input: type a comment and save it with
   `<C-s>`. `q` sends your annotations to the agent. Every review key works on the new side, your file's own buffer,
   too: those Vim uses there (to edit, move or search) follow `<LocalLeader>` (`\a`, `\q`, `\?` in a clean Neovim).

[Getting started](https://ksysoev.github.io/duet.nvim/getting-started.html) (`:help duet-getting-started`) walks you
through a whole first session.

<!-- landing: skip -->

## Documentation

`:help duet` covers every command, option, key and MCP tool, the Lua API and the adapter interface. The same manual is
on the web, one page per chapter, with search: https://ksysoev.github.io/duet.nvim/

Contributing: [CONTRIBUTING.md](CONTRIBUTING.md) (tooling, CI, the site, demo clips, releasing) and
[AGENTS.md](AGENTS.md) (architecture, conventions).
