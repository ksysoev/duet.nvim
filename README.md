# duet.nvim

[![CI](https://github.com/ksysoev/duet.nvim/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/ksysoev/duet.nvim/actions/workflows/ci.yml?query=branch%3Amain)
[![codecov](https://codecov.io/gh/ksysoev/duet.nvim/graph/badge.svg)](https://codecov.io/gh/ksysoev/duet.nvim)
[![LuaRocks](https://img.shields.io/luarocks/v/ksysoev/duet.nvim?logo=lua&color=purple)](https://luarocks.org/modules/ksysoev/duet.nvim)
[![Release](https://img.shields.io/github/v/release/ksysoev/duet.nvim?sort=semver)](https://github.com/ksysoev/duet.nvim/releases)
[![Neovim](https://img.shields.io/badge/Neovim-0.11%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![License: MIT](https://img.shields.io/github/license/ksysoev/duet.nvim)](LICENSE)

**Pair with your AI coding agent in Neovim: review its changes line by line, and let it drive your editor.**

<img width="1280" alt="duet: Claude walks the user through its change in a review tab: a Mermaid diagram of it in a float, each step marked in the diff with its note; a question is added on a step, handed back, and Claude answers it" src="https://ksysoev.github.io/duet.nvim/demo/walkthrough.gif" />

<sub>The clips are rendered on CI by replaying a recorded Claude Code session.</sub>

> **Early development.** It works day to day, but expect breaking changes. See the
> [architecture & roadmap](https://github.com/ksysoev/duet.nvim/issues/1).

**Documentation:** the manual is online at [ksysoev.github.io/duet.nvim](https://ksysoev.github.io/duet.nvim/), and
in Neovim as `:help duet`.

duet is a Neovim plugin for pairing with AI coding agents. It runs the agent CLI in a Neovim terminal and sends it
context (files, selections, diagnostics, prompt templates). It lets the agent drive the editor through an MCP server
(open files, show documents, read editor context). And it adds a review loop: annotate diffs, documents and plans line
by line, and hand the result back to the agent in the [revdiff](https://github.com/umputun/revdiff) annotation format.
duet is agent-agnostic; Claude Code and Codex CLI are built in.

## What it does

New to duet? [Getting started](https://ksysoev.github.io/duet.nvim/getting-started.html) (`:help duet-getting-started`)
walks you through a first session, from install to a review sent to the agent.

- **You → the agent.** The agent CLI runs in a Neovim terminal (`:Duet` toggles it). `:Duet send` and `:Duet ask`
  send it text with placeholders such as `{file}`, `{selection}` and `{diagnostics}`, filled in from the
  editor. File references in its output open with `gf` or a CTRL-click.
- **The agent → you.** duet gives the agent an MCP server with tools to drive the editor: `open_file` (show a file at
  some lines), `show` (a document or file in a buffer), `get_context` (what you are looking at), `request_review` and
  `review_document` (ask you for a review and wait for it).
- **Review loop.** `:Duet review` opens the agent's changes in a diff tab; annotate lines, ranges or files, and `q`
  sends the annotations to the agent. `:Duet annotate` annotates a document.
- **PR review.** `:Duet review-pr PR 123` (or the `review-pr` skill and MCP prompt) has the agent walk you through a
  pull request, anyone's, ordered by risk: its concerns checked first, the low-risk files last with reasons. Your
  annotations become a draft PR review, posted with `gh` only once you approve it.
- **Walkthrough.** Ask the agent to walk you through its change (or run `:Duet walkthrough`): the review tab lists
  its tour, the overview, then groups of steps, each marked in the diff with its range highlighted. A Mermaid diagram
  in the tour shows in a float over the diff (`gm`). Step through with `]s`/`[s`, annotate as you go, and `q` hands
  your notes back to the agent.
- **Plan review.** With Claude Code, a plan the agent wrote in plan mode opens as a review before it starts: annotate
  its lines, and `q` sends the notes back as its feedback; the agent stays in plan mode and revises the plan.

<img width="1280" alt="duet: Claude asks for a review in Neovim, a line is annotated, Claude fixes it" src="https://ksysoev.github.io/duet.nvim/demo/review.gif" />

<img width="1280" alt="duet: :Duet review-pr has Claude walk the user through a pull request ordered by risk; a step is annotated, and Claude drafts the PR review from the note for approval" src="https://ksysoev.github.io/duet.nvim/demo/review-pr.gif" />

<img width="1280" alt="duet: Claude's plan opens as a review in Neovim, a line of it is annotated, and Claude revises the plan with the note" src="https://ksysoev.github.io/duet.nvim/demo/plan.gif" />

## Requirements

- Neovim >= 0.11 (no other plugins needed)
- `git`, for reviews
- An agent CLI: [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`, the default) or
  [Codex CLI](https://github.com/openai/codex) (`codex`)
- A [Nerd Font](https://www.nerdfonts.com) (v3) as your terminal's font, for duet's icons (the review and walkthrough
  signs, the statusline, the terminal title). Without one, set plain characters: `review.annotation_sign`,
  `review.questions.sign`, `review.walkthrough.sign` and `title.icons` take your own, and
  `require("duet").status({ icons = false })` leaves the statusline's icon out (`:help duet-requirements`)

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim), with keys of your choice mapped to duet's `<Plug>` mappings
(`:help duet-plug`; duet maps no global keys but the CTRL-click on file links):

```lua
{
  "ksysoev/duet.nvim",
  cmd = "Duet",
  opts = {},
  keys = {
    { "<leader>aa", "<Plug>(duet-toggle)", desc = "Duet: toggle the agent" },
    { "<leader>ap", "<Plug>(duet-send)", desc = "Duet: prompt" },
    {
      "<leader>ap",
      "<Plug>(duet-send-selection)",
      mode = "x",
      desc = "Duet: prompt about the selection",
    },
    {
      "<leader>ak",
      "<Plug>(duet-ask)",
      mode = { "n", "x" },
      desc = "Duet: ask with a prompt template",
    },
    { "<leader>ar", "<Plug>(duet-review)", desc = "Duet: review" },
    { "<leader>an", "<Plug>(duet-annotate)", desc = "Duet: annotate" },
    { "<leader>ah", "<Plug>(duet-history)", desc = "Duet: history" },
  },
}
```

`setup()` is optional; `opts` holds your options (`:help duet-config`). For LazyVim, with a which-key group and a note
on its AI extras that use the same keys, see `:help duet-lazyvim`. Other ways to install: `:help duet-installation`.

lazy.nvim loads duet on its first command or key, so until then `:checkhealth duet` finds no check
(`No healthcheck found for "duet" plugin.`): run `:Lazy load duet.nvim` (or `:Duet`) first.

With [rocks.nvim](https://github.com/lumen-oss/rocks.nvim), from [LuaRocks](https://luarocks.org) (from the first
release, v0.1.0, on):

```vim
:Rocks install duet.nvim
```

## Quick start

Try it in a clean Neovim, in one of your git projects, with `claude` on your `PATH`:

```sh
git clone https://github.com/ksysoev/duet.nvim /tmp/duet.nvim
cd path/to/your/project
nvim --clean --cmd "set rtp^=/tmp/duet.nvim" some/file.lua
```

Open the agent:

```vim
:Duet
```

Claude Code opens in a split on the right (in a new folder it first asks whether you trust it: choose "Yes, I trust
this folder", not the first option). Talk to it there as usual. `<C-q>` leaves Terminal mode, and `:Duet` hides it and
shows it again. Send it context from the editor:

```vim
:Duet send Explain {file}
```

`{file}` becomes a reference to the file you were in. Select some lines and run `:'<,'>Duet send Refactor {selection}`
to send them as a code block, or pick a prompt template with `:Duet ask`.

Ask the agent to show you something, e.g. "open the function that loads the config" or "show me a summary of your
plan in the editor": it opens the file at those lines (`open_file`) or a document in a buffer (`show`).
`:Duet history` lists the documents it showed and your past reviews, newest first, to open one again.

Once it has changed some files, review the changes:

```vim
:Duet review
```

A review tab opens: the changed files on the left, the diff of one of them on the right. `<CR>` on a file moves to its
diff. The new side is your file's own buffer, so there the review's keys follow `<LocalLeader>` (`\` in a clean
Neovim): on a line, `\a` opens an input; type a comment and save it with `<C-s>`. `\q` closes the review and sends
your annotations to the agent. In the file list and on the old side the keys need no `\` (`a`, `q`); `?` lists them.

For the full documentation, build the help tags once with `:helptags /tmp/duet.nvim/doc`, then `:help duet`.

## Documentation

`:help duet` covers every command, option, key and MCP tool, the Lua API and the adapter interface, and has a
troubleshooting chapter (`:help duet-troubleshooting`). Start with `:help duet-keymaps` for the keys. The same
manual is on the web, one page per chapter, with search: https://ksysoev.github.io/duet.nvim/

## Compared with

- [revdiff](https://github.com/umputun/revdiff): a terminal UI for reviewing diffs, files and documents with inline
  annotations, which it writes to stdout for scripts and agents; its Claude Code plugins review changes and plans.
  duet writes revdiff's annotation format byte for byte and reads its files (`:Duet review --annotations=<file>`); its
  reviews run inside Neovim, on your own buffers, and an agent with MCP can ask for one and wait for it.
- [sidekick.nvim](https://github.com/folke/sidekick.nvim): Copilot's Next Edit Suggestions plus a terminal for AI
  CLIs, with context and prompt templates. duet's terminal and context cover similar ground and add the other two
  directions: MCP tools that let the agent drive the editor, and the review loop.
- [review.nvim](https://github.com/georgeguimaraes/review.nvim): review comments on a diff in Neovim, exported as
  markdown to the clipboard, to sidekick.nvim's agent terminal, or to a callback (e.g. a tmux pane). In duet the
  agent can also ask for a review itself and wait for your annotations as the answer to a tool call.

## Credits

- [revdiff](https://github.com/umputun/revdiff) by umputun: the annotation format and the review loop that duet
  follows.
- [sidekick.nvim](https://github.com/folke/sidekick.nvim) by folke: the agent terminal and context ideas.
- [mini.test](https://github.com/nvim-mini/mini.nvim) by echasnovski: the test framework.

## Development

Tooling is managed with [mise](https://mise.jdx.dev):

```sh
mise trust && mise install   # once: installs the pinned StyLua, selene and lua-language-server
mise run fmt                 # format
mise run check               # lint (with the type check) + tests (run before opening a PR)
```

Tests use [mini.test](https://github.com/nvim-mini/mini.nvim), which is cloned into `.tests/` on first run. They use
the `nvim` on your `PATH`; set `DUET_NVIM_BIN` to test another binary. To try the plugin in a clean editor:
`nvim --clean -u tests/minimal_init.lua`.

The demo clips above are rendered from the [VHS](https://github.com/charmbracelet/vhs) tapes in `demo/` by replaying
a recorded Claude Code session: the real Claude Code CLI (an exact version, pinned in `demo/deps.sh` and installed by
the task into `.tests/demo/`, never the `claude` on your `PATH`) runs in duet's terminal with a Claude home of its own,
and talks to a local mock of the Messages API (`demo/mock.lua`, run with `nvim -l`) instead of Anthropic's. The mock
answers each model request with the next reply recorded in `demo/fixtures/<clip>/`. Claude Code's own screens and tool
calls (duet's MCP tools, the plan hook, edits, Bash) run as in a real session; only the model's replies are canned.
In plan mode Claude Code names its plan file at random, so replay gives a reply that writes the recorded plan file
the take's name instead. The PR review clip's `gh` is a fake (`demo/gh.lua`): a recording runs your `gh` for each read
Claude asks for and saves its output in `demo/fixtures/review-pr/gh.json`, which a replay prints again, with no `gh`
login and no network. It refuses anything but a read (a review, a comment, any POST) in both modes, and the take fails.

- **Replay**: `mise run demo` renders every clip that has a fixture into `demo/out/<clip>.gif` (`mise run demo
  review` renders one). It needs no login and makes no model call. A take that asks for a reply the fixture does not
  have (Claude Code or duet now behaves differently) stops with an error that names the clip and the request: record
  the clip again. Replay warns when a fixture was recorded with another Claude Code version.
- **Record**: `mise run demo:record review` runs the same take against the real API with your credentials:
  `ANTHROPIC_API_KEY`, or `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token`. The mock passes each request on with
  them (curl) and writes the replies, the Claude Code version and the scene's commit to `demo/fixtures/review/`; the
  take's Claude Code never sees them, and the fixture never holds them: the mock replaces them with `<redacted>` in
  what it saves, and the task refuses a recording that still has them. Watch `demo/out/review.gif`, record again until the take reads well, and commit
  the fixture.

Both need `vhs` (`brew install vhs`), `npm` (to install the pinned Claude Code once), `curl` (to download the pinned
mmdflux once, for the walkthrough) and the demo's font (`mise run
demo:font` once: JetBrainsMono Nerd Font, into `~/Library/Fonts` on macOS or `$XDG_DATA_HOME/fonts`, by default
`~/.local/share/fonts`, on Linux). Each take runs in a scratch project at `/tmp/duet-demo` (`demo/project.sh`; each
scene is duet.nvim itself before a PR, with that PR's change uncommitted: #502 for the walkthrough, #554 for the review
clip; the plan clip's is duet.nvim before issue #453, which Claude plans; the PR review clip's is duet.nvim at the
base of PR #572, which Claude reviews, its `origin` a local repository that serves the PR's head as GitHub would). The demo's editor has Tokyo Night, nvim-web-devicons and lualine, which the task fetches into the demo's own
Neovim data directory (`NVIM_APPNAME=duet-demo`), and renders the walkthrough's Mermaid diagram with
[mmdflux](https://github.com/kevinswiber/mmdflux), which the task downloads into `.tests/demo/` (macOS, and Linux on
x86-64); their commits and the font's and mmdflux's releases are pinned in `demo/deps.sh`.

The clips are not committed. The `Site` workflow renders every clip that has a fixture (`mise run demo:ci`, on Linux:
`mise run demo` with vhs and ttyd pinned as tools of that task; the fixtures are recorded on macOS, so on Linux
`/private/tmp` is linked to `/tmp`) and publishes them with the site, at
`https://ksysoev.github.io/duet.nvim/demo/<clip>.gif`, which this README and the site's landing page show. It runs on
each push to `main` that changes duet (`lua/`, `bridge/`, `plugin/`), the demo (`demo/`), the site or the tools'
pins (`mise.toml`, `mise.lock`), so the clips follow the UI. A clip that fails to render fails the run, naming the clip, and nothing is deployed: the site keeps its
last good version. A pull request that changes those paths gets the clips as the workflow artifact `demo-gifs`, and
deploys nothing.

See [AGENTS.md](AGENTS.md) for architecture and contribution guidelines.
