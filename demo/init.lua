-- The demo's editor config: this checkout of duet with Claude Code, a stock dark colorscheme
-- and nothing of the user's own. demo/render.sh starts Neovim with it (`nvim -u demo/init.lua`).

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)

vim.o.termguicolors = true
vim.cmd.colorscheme("habamax")
vim.o.number = true
vim.o.signcolumn = "yes"
vim.o.laststatus = 2
vim.o.showtabline = 0
vim.o.swapfile = false
vim.o.shada = ""
vim.o.cmdheight = 1
vim.o.mouse = ""
vim.o.hlsearch = false

local plugins = vim.fn.stdpath("state") .. "/claude-plugins"
vim.fn.mkdir(plugins, "p")

---@type table the options set here; setup() merges them over the defaults
local opts = {
  agent = "claude",
  agents = {
    claude = {
      args = {
        -- No permission dialog in a take: edits are accepted, and duet's tools allowed.
        "--permission-mode",
        "acceptEdits",
        "--allowedTools",
        "mcp__duet__open_file,mcp__duet__show,mcp__duet__request_review,mcp__duet__walkthrough,mcp__duet__get_context,Bash(git *)",
        -- Nothing of the user's own Claude Code setup on screen: no user settings (status
        -- line, plugins, hooks) and no MCP servers but duet's.
        "--setting-sources",
        "project",
        "--strict-mcp-config",
        "--model",
        vim.env.DUET_DEMO_MODEL or "sonnet",
      },
      env = {
        -- No "Update available" notice in a frame.
        DISABLE_AUTOUPDATER = "1",
        -- No "LSP plugin recommendation" dialog (it takes the keys typed for the prompt): an
        -- empty plugin directory of its own (demo/render.sh empties it), with no marketplace.
        CLAUDE_CODE_PLUGIN_CACHE_DIR = plugins,
        CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1",
      },
    },
  },
  -- Room for the code and a document next to Claude in a 1280-pixel frame.
  terminal = { split = { width = 52 } },
  review = {
    -- With the default, the new side is the file's own buffer, where `a` is Vim's append.
    worktree_buffer = false,
  },
}
require("duet").setup(opts)

-- Reads and edits through Claude's own tools (allowed in this mode), not shell commands such as
-- sed or grep (which may ask for permission and stop the take).
require("duet.launch").register_system_prompt(
  "demo",
  "Read and search files with your Read and Grep tools and change them with your Edit tool, never "
    .. "with shell commands such as cat, grep or sed. Keep replies short."
)
