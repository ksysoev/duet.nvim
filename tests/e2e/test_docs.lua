-- Acceptance tests of the documentation (issue #28), the way a new user meets it: `:help duet`
-- in a Neovim with only the plugin on 'runtimepath', and the README's quick start, run as
-- written. The child is "bare" (`e.new_set({ bare = true })`): the plugin on 'runtimepath',
-- no setup(), as the quick start's `nvim --clean --cmd "set rtp^=<clone>"` gives (the child
-- loads it from this checkout instead of a clone). Its agent is a `claude` on PATH that runs
-- the fake agent in its Claude-like mode (e.claude_on_path).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T, child = e.new_set({ bare = true })

---Help tag of a `config.schema` key, as tests/test_doc.lua names it: `*` segments dropped,
---the rest joined with `-`.
---@param key string
---@return string
local function config_tag(key)
  local parts = vim.tbl_filter(function(part)
    return part ~= "*"
  end, vim.split(key, ".", { plain = true }))
  return "duet-config-" .. table.concat(parts, "-")
end

---The fenced blocks of the README section `heading` (up to the next `## ` heading), in order:
---`{ lang, lines }`.
---@param heading string e.g. "## Quick start"
---@return { lang: string, lines: string[] }[]
local function readme_blocks(heading)
  local blocks, inside, block = {}, false, nil
  for _, line in ipairs(vim.fn.readfile("README.md")) do
    if line == heading then
      inside = true
    elseif inside and line:match("^## ") then
      break
    elseif inside then
      local lang = line:match("^```(%w*)$")
      if lang and not block then
        block = { lang = lang, lines = {} }
      elseif line == "```" and block then
        blocks[#blocks + 1] = block
        block = nil
      elseif block then
        table.insert(block.lines, line)
      end
    end
  end
  return blocks
end

---Run the lines of a ```vim block of the README as typed on the command line.
---@param block { lang: string, lines: string[] }
local function run_vim_block(block)
  eq(block.lang, "vim")
  for _, line in ipairs(block.lines) do
    eq(line:sub(1, 1), ":")
    e.cmd(child, line:sub(2))
  end
end

-- Criterion 1 ------------------------------------------------------------------------------

T[":help duet works for every command and option"] = function()
  -- A copy of the doc, with its tags built as a user's :helptags would (the repo's doc/ gets
  -- no tags file), first on 'runtimepath'.
  local root = child.home .. "/help"
  vim.fn.mkdir(root .. "/doc", "p")
  vim.fn.writefile(vim.fn.readfile("doc/duet.txt"), root .. "/doc/duet.txt")
  child.lua(
    [[
    local root = ...
    vim.cmd("helptags " .. vim.fn.fnameescape(root .. "/doc"))
    vim.opt.runtimepath:prepend(root)
  ]],
    { root }
  )

  local tags = { "duet" }
  for _, name in ipairs(dofile("lua/duet/commands.lua").names()) do
    tags[#tags + 1] = ":Duet-" .. name
  end
  local keys = vim.tbl_keys(require("duet.config").schema)
  table.sort(keys)
  for _, key in ipairs(keys) do
    tags[#tags + 1] = config_tag(key)
  end

  -- Each `:help <tag>` opens duet.txt with the cursor on the line of `*<tag>*`.
  local wrong = child.lua(
    [[
    local tags = ...
    local wrong = {}
    for _, tag in ipairs(tags) do
      local ok, err = pcall(vim.cmd, "help " .. tag)
      local name = vim.api.nvim_buf_get_name(0)
      local line = vim.api.nvim_get_current_line()
      if not ok then
        wrong[#wrong + 1] = tag .. ": " .. tostring(err)
      elseif vim.fs.basename(name) ~= "duet.txt" or vim.bo.buftype ~= "help" then
        wrong[#wrong + 1] = tag .. ": opened " .. name
      elseif not line:find("*" .. tag .. "*", 1, true) then
        wrong[#wrong + 1] = tag .. ": cursor on " .. line
      end
    end
    return wrong
  ]],
    { tags }
  )
  eq(wrong, {})
  MiniTest.expect.no_equality(#tags, 1)
end

-- Criterion 2 ------------------------------------------------------------------------------

T["README quick start works on a clean Neovim"] = function()
  local blocks = readme_blocks("## Quick start")
  eq(#blocks, 4)

  -- The shell block: clone, then start a clean Neovim with the clone on 'runtimepath'.
  eq(blocks[1].lang, "sh")
  local clone = blocks[1].lines[1]:match("^git clone https://github%.com/ksysoev/duet%.nvim (%S+)$")
  MiniTest.expect.no_equality(clone, nil)
  local start = blocks[1].lines[#blocks[1].lines]
  eq(vim.startswith(start, ('nvim --clean --cmd "set rtp^=%s" '):format(clone)), true)

  -- A git project with a file open, as `nvim … some/file.lua` gives.
  h.git_repo({ { files = { ["hello.lua"] = { "local a = 1", "return a" } }, message = "initial" } }, {
    root = child.project,
  })
  e.claude_on_path(child)
  e.cmd(child, "edit hello.lua")

  -- `:Duet` opens the agent.
  run_vim_block(blocks[2])
  e.wait_for_event(child, "ready")
  eq(e.session(child).visible, true)

  -- `:Duet send Explain {file}` sends a reference to the file.
  run_vim_block(blocks[3])
  local prompts = e.wait_for_prompts(child, 1)
  eq(prompts[1], "Explain @hello.lua")

  -- The agent changes the file; `:Duet review` shows the change.
  h.write_file(child.project, "hello.lua", { "local a = 2", "return a" })
  run_vim_block(blocks[4])
  e.wait_for_screen(child, "M +1 -1 hello.lua")
  -- `<CR>` on the file moves to its diff, the file's own buffer: `\a`, a comment, <C-s>, `\q`.
  e.search(child, "hello.lua")
  e.type(child, "<CR>")
  if
    not h.wait(function()
      return child.lua_get([[vim.api.nvim_buf_get_name(0)]]) == child.project .. "/hello.lua"
    end, e.TIMEOUT)
  then
    error("the review's diff does not show hello.lua: " .. vim.inspect(e.where(child)))
  end
  e.type(child, "1G", "\\a", "use 3", "<C-s>")
  e.type(child, "\\q")
  prompts = e.wait_for_prompts(child, 2)
  eq(vim.endswith(prompts[2], "\n\n## hello.lua:1 (+)\nuse 3\n"), true)
end

return T
