# duet.nvim

**Pair with your AI coding agent in Neovim: review its changes line by line, and let it drive your editor.**

<img width="1280" alt="duet: Claude asks for a review in Neovim, a line is annotated, Claude fixes it" src="https://github.com/user-attachments/assets/c9ed14d9-d2ad-46b1-b33b-1ab6337e657a" />

> **Early development.** It works day to day, but expect breaking changes. See the
> [architecture & roadmap](https://github.com/ksysoev/duet.nvim/issues/1).

duet is a Neovim plugin for pairing with AI coding agents. It runs the agent CLI in a Neovim terminal and sends it
context (files, selections, diagnostics, prompt templates). It lets the agent drive the editor through an MCP server
(open files, show documents, read editor context). And it adds a review loop: annotate diffs, documents and plans line
by line, and hand the result back to the agent in the [revdiff](https://github.com/umputun/revdiff) annotation format.
duet is agent-agnostic; Claude Code is the first supported agent.

https://github.com/user-attachments/assets/a359a542-f69b-4669-b12a-3680368288fb

## Requirements

- Neovim >= 0.11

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

The demo clips above are recorded from the [VHS](https://github.com/charmbracelet/vhs) tapes in `demo/`, with a
real Claude Code session in a scratch project at `/tmp/duet-demo`. With `vhs` (`brew install vhs`) and a logged-in
`claude`, `mise run demo` renders `demo/out/hero.gif` and `demo/out/walkthrough.mp4` (`mise run demo hero` renders
one). Claude's answers vary, so watch each take and record it again until it reads well. The clips are not committed:
drag them into a GitHub PR or issue comment to upload them, and put the `user-attachments` links in this README.

See [AGENTS.md](AGENTS.md) for architecture and contribution guidelines.
