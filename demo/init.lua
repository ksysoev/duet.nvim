-- The demo's editor config: this checkout of duet with Claude Code, Tokyo Night, file icons and a
-- lualine statusline, and nothing of the user's own. demo/render.sh starts Neovim with it (`nvim
-- -u demo/init.lua`), once it has fetched the plugins at the commits demo/deps.sh pins into the
-- demo's own 'packpath' (NVIM_APPNAME=duet-demo). duet itself depends on none of them.
-- Claude Code is the pinned one ($DUET_DEMO_CLAUDE), with a home of its own
-- ($DUET_DEMO_CLAUDE_HOME), talking to the demo's mock of the Messages API ($DUET_DEMO_BASE_URL),
-- all three set by demo/render.sh, which also installs the walkthrough's diagram renderer, mmdflux
-- ($DUET_DEMO_MMDFLUX, set for a take of that clip), at the release demo/deps.sh pins.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)

for _, plugin in ipairs({ "tokyonight.nvim", "nvim-web-devicons", "lualine.nvim" }) do
  local ok, err = pcall(vim.cmd.packadd, plugin)
  if not ok then
    -- Quit rather than leave a half-made editor for the tape to record: the tape's wait then
    -- fails.
    -- selene: allow(incorrect_standard_library_use)
    io.stderr:write(("demo: %s is missing (run the demo with `mise run demo`): %s\n"):format(plugin, err))
    vim.cmd.cquit()
  end
end

vim.o.termguicolors = true
require("tokyonight").setup({
  style = "night",
  -- duet's groups that link to Comment are too dim on Tokyo Night for the text they carry in a
  -- clip: a walkthrough's notes and summaries, and the review's description.
  on_highlights = function(hl, c)
    for _, group in ipairs({ "DuetWalkthroughNote", "DuetWalkthroughSummary", "DuetReviewDescription" }) do
      hl[group] = { fg = c.fg_dark }
    end
  end,
})
vim.cmd.colorscheme("tokyonight-night")
require("nvim-web-devicons").setup()
-- One statusline across the bottom: the file's icon with its filetype on the right.
require("lualine").setup({
  options = { theme = "tokyonight", globalstatus = true },
  sections = { lualine_x = { "filetype" } },
})
-- A diff's filler lines as a light hatch, not a row of dashes.
vim.opt.fillchars:append({ diff = "╱" })
vim.o.number = true
vim.o.signcolumn = "yes"
vim.o.showtabline = 0
vim.o.swapfile = false
vim.o.shada = ""
vim.o.cmdheight = 1
vim.o.mouse = ""
vim.o.hlsearch = false

local plugins = vim.fn.stdpath("state") .. "/claude-plugins"
vim.fn.mkdir(plugins, "p")

for _, name in ipairs({ "DUET_DEMO_CLAUDE", "DUET_DEMO_CLAUDE_HOME", "DUET_DEMO_BASE_URL" }) do
  if (vim.env[name] or "") == "" then
    -- selene: allow(incorrect_standard_library_use)
    io.stderr:write(("demo: $%s is not set (run the demo with `mise run demo`)\n"):format(name))
    vim.cmd.cquit()
  end
end

---@type table the options set here; setup() merges them over the defaults
local opts = {
  agent = "claude",
  agents = {
    claude = {
      cmd = { vim.env.DUET_DEMO_CLAUDE },
      args = {
        -- No permission dialog in a take: edits are accepted, and duet's tools allowed. A tape
        -- may start Claude in another mode ($DUET_DEMO_PERMISSION_MODE: the plan clip's plan).
        "--permission-mode",
        (vim.env.DUET_DEMO_PERMISSION_MODE or "") ~= "" and vim.env.DUET_DEMO_PERMISSION_MODE or "acceptEdits",
        "--allowedTools",
        -- gh is the demo's fake (demo/gh.lua), which lets only reads through.
        "mcp__duet__open_file,mcp__duet__show,mcp__duet__request_review,mcp__duet__review_document,"
          .. "mcp__duet__walkthrough,mcp__duet__get_context,Bash(git *),Bash(gh *)",
        -- Nothing of the user's own Claude Code setup on screen: no user settings (status
        -- line, plugins, hooks) and no MCP servers but duet's.
        "--setting-sources",
        "project",
        "--strict-mcp-config",
        "--model",
        vim.env.DUET_DEMO_MODEL or "sonnet",
      },
      env = {
        -- The mock, with a token of its own: a bearer token (unlike an API key) asks for no
        -- confirmation. The mock answers any.
        ANTHROPIC_BASE_URL = vim.env.DUET_DEMO_BASE_URL,
        ANTHROPIC_AUTH_TOKEN = "duet-demo",
        -- Its home: no login, and the first-run screens done (demo/render.sh seeds .claude.json).
        CLAUDE_CONFIG_DIR = vim.env.DUET_DEMO_CLAUDE_HOME,
        -- No request but the model's (telemetry, error reports, update checks): replay answers
        -- only those.
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1",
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
  -- The pinned renderer, never one on the user's PATH (none for a clip without diagrams).
  diagrams = { cmd = (vim.env.DUET_DEMO_MMDFLUX or "") ~= "" and { vim.env.DUET_DEMO_MMDFLUX } or false },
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
    .. "with shell commands such as cat, grep or sed. Do the work yourself: start no subagents. Keep replies "
    .. "short."
)
