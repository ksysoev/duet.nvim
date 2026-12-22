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

<img width="1280" height="720" alt="duet: Claude walks the user through its change in a review tab: the overview on a page in the diff area with its Mermaid diagram in place, each step marked in the diff with its note; a question is added on a step, handed back, and Claude answers it" src="https://ksysoev.github.io/duet.nvim/demo/explain.gif" />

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

### Explain

Ask the agent to explain its change, or run `:Duet explain`: the review tab lists its tour, the overview,
then groups of steps, each marked in the diff. The overview and a text-only step show on a page in the diff area, in
place of a file, each Mermaid diagram rendered in its place. A page is a markdown buffer: Neovim's markdown
highlighting draws it, or a render plugin such as [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim)
(tables aligned, headings drawn). A page opens with the focus in it, and the step keys go on from there. The agent can stop the tour at a page, before or after any step, to explain a concept the notes cannot
carry: a protocol, a lifecycle, a data flow.
Step through with `]s` and `[s`, annotate as you go, and `q` hands your notes back. `:Duet explain PR 123`
explains a pull request: the agent reads it with `gh`, walks you through it read-only, and answers your annotations
without touching the code.
[More in the manual](https://ksysoev.github.io/duet.nvim/commands.html#%3ADuet-explain)

### Review loop

`:Duet review` opens the agent's changes in a diff tab: annotate lines, ranges or files, and `q` sends your notes to
the agent. The agent can ask for a review itself and wait for your annotations as the answer. `c` asks about a line in a
side conversation over the review, without ending it; it works in explanations, documents and plans too. `:Duet
annotate` annotates a document.
[More in the manual](https://ksysoev.github.io/duet.nvim/review.html#duet-review)

<details><summary>Watch the demo</summary>

<img width="1280" height="720" alt="duet: Claude asks for a review in Neovim, a line is annotated, Claude fixes it" src="https://ksysoev.github.io/duet.nvim/demo/review.gif" />

</details>

### Plan review

With Claude Code or GitHub Copilot CLI, a plan the agent wrote in plan mode opens as a review before it starts.
Annotate its lines, and `q` sends your notes back as its feedback: the agent stays in plan mode and revises the plan.
[More in the manual](https://ksysoev.github.io/duet.nvim/review.html#duet-plan)

<details><summary>Watch the demo</summary>

<img width="1280" height="720" alt="duet: Claude's plan opens as a review in Neovim, a line of it is annotated, and Claude revises the plan with the note" src="https://ksysoev.github.io/duet.nvim/demo/plan.gif" />

</details>

### And more

- **Send context.** The agent CLI runs in a Neovim terminal (`:Duet` toggles it). `:Duet send` and `:Duet ask` send
  it text with placeholders such as `{file}`, `{selection}` and `{diagnostics}`, filled in from the editor. Typed in
  the agent's own prompt (`what does {this} do?`), they reach Claude Code, Codex, pi and opencode 2.x through their prompt
  hooks when you submit.
  [Sending](https://ksysoev.github.io/duet.nvim/send.html#duet-send)
- **Notes.** Leave notes on lines of your files as you read them in your own windows (`:Duet note add`), across
  files, kept per project and drawn in place; `:Duet note list` and `:Duet note next` browse them, and
  `:Duet note send` hands them all to the agent in one prompt.
  [Notes](https://ksysoev.github.io/duet.nvim/notes.html#duet-notes)
- **The agent drives your editor.** duet gives the agent an MCP server with tools for the editor: `open_file` shows a
  file at the lines it means, `show` puts a document or file in a buffer, `get_context` reads what you are looking
  at, and `ask_user` asks you a question in a popup and waits for your answer. [Tools](https://ksysoev.github.io/duet.nvim/agents.html#duet-tools)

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
  [mermaid-ascii](https://github.com/AlexanderGrooff/mermaid-ascii) (or your own command, `diagrams.cmd`): draws an
  explanation's diagrams as text; without one they are shown as Mermaid source.
  [Diagrams](https://ksysoev.github.io/duet.nvim/diagrams.html#duet-diagrams)
- [`gh`](https://cli.github.com): an agent walking you through a pull request reads it with `gh pr view`; without it
  the agent reads it with git alone.
  [Explain](https://ksysoev.github.io/duet.nvim/agents.html#duet-prompts-explain)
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
    { "<leader>ao", "<Plug>(duet-note-add)", mode = { "n", "x" }, desc = "Duet: add a note" },
    { "<leader>a]", "<Plug>(duet-note-next)", desc = "Duet: next note" },
    { "<leader>a[", "<Plug>(duet-note-prev)", desc = "Duet: previous note" },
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
