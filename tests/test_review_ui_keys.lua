-- The review's keys against the explanation-key check (issue #565): every key duet maps on the
-- buffers of an explanation's review (the panel, a scratch diff buffer and the file's own buffer)
-- is one `config.check_explain_keys` refuses as an explanation key, and one the table of the
-- review's keys has (duet.review.keys, #567), so neither can fall behind what the review maps; and every key that
-- table gives the file's own buffer (`own`) is mapped there. In a child Neovim, the explanation
-- submitted through the broker from a session of a fake agent (`cat`).

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

-- In the child: a git project whose zeta.lua (z1 z2 z3) has uncommitted changes, so the review
-- shows its old side in a scratch buffer and its new side in the file's own buffer; a session of
-- the fake agent, and an explanation of the change submitted from it, shown.
local PRELUDE = [[
  local project = ...
  vim.fn.mkdir(project, "p")
  vim.cmd.cd(project)
  local root = vim.fs.normalize(vim.uv.fs_realpath(project))
  h.git_repo({
    { files = { ["zeta.lua"] = { "z1", "z2", "z3" } }, message = "initial" },
    { files = { ["zeta.lua"] = { "z1", "Z2", "Z3" } } },
  }, { root = root })
  h.fake_agent({ script = "cat" })
  require("duet").setup({ agent = "fake", review = { key_guard_ms = 0 } })
  local s = assert(require("duet.terminal").open())
  assert(require("duet.broker").submit(s.id, "explain", {
    title = "Rename",
    overview = "Upper-cased lines.",
    groups = {
      {
        title = "Zeta",
        steps = { { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 } },
      },
    },
  }))
  assert(_G.wait(function()
    local review = require("duet.review.session").current()
    -- The overview's page in place of a file (#777).
    return review ~= nil and review.view.files ~= nil and review.view:page_shown()
  end), "no review")
  -- The file's windows: zeta.lua, shown as from the panel.
  require("duet.review.ui").current():show("zeta.lua")
  assert(_G.wait(function()
    return require("duet.review.ui").current().shown == "zeta.lua"
  end), "zeta.lua not shown")
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.lua(PRELUDE, { child.home .. "/project" })
    end,
    post_case = child.stop,
  },
})

-- Diff mode's own keys, which the review relies on and maps on none of its buffers: a
-- explanation key may not be one either (a key that starts with `]c` makes `]c` wait).
local DIFF_MODE_KEYS = { "]c", "[c" }

T["every key an explanation's review maps is refused as an explanation key"] = function()
  local got = child.lua(
    [[
    local diff_mode_keys = ...
    local config = require("duet.config")
    local view = require("duet.review.ui").current()
    local wins = view:windows()
    local bufs = {
      panel = view:panel_buffer(),
      scratch = vim.api.nvim_win_get_buf(wins.old),
      own = vim.api.nvim_win_get_buf(wins.new),
    }
    -- The explanation's own keys are the keys being configured: each is mapped, and is not
    -- refused as itself. The check compares them with each other on its own.
    local explain = {}
    local configured = config.explain_keys()
    for _, name in ipairs(require("duet.review.keys").explain) do
      if configured[name] then
        explain[vim.keycode(configured[name])] = true
      end
    end
    local keys, seen = {}, {}
    local function add(lhs, where)
      -- By the key as typed: Neovim nightly gives a `\` of a map's lhs as `<Bslash>`.
      local key = vim.keycode(lhs)
      if not explain[key] and not seen[key] then
        seen[key] = true
        keys[#keys + 1] = { lhs = lhs, where = where }
      end
    end
    for where, buf in pairs(bufs) do
      for _, mode in ipairs({ "n", "x", "s", "o", "i", "c", "t" }) do
        for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
          if vim.startswith(map.desc or "", "duet: ") then
            add(map.lhs, where)
          end
        end
      end
    end
    for _, lhs in ipairs(diff_mode_keys) do
      add(lhs, "diff mode")
    end
    -- A key the check does not refuse, or refuses for another reason than the review's keys.
    local missed = {}
    for _, key in ipairs(keys) do
      local err = config.check_explain_keys({ next_step = key.lhs })
      if not (err and (err:find("a key of the review", 1, true) or err:find("the review's key", 1, true))) then
        missed[#missed + 1] = ("%s (%s): %s"):format(key.lhs, key.where, err or "accepted")
      end
    end
    table.sort(missed)
    -- A key mapped that the table of the review's keys does not have (duet.review.keys, #567):
    -- its lhs, after <LocalLeader> for the file's own buffer, and the panel's mouse keys.
    local K = require("duet.review.keys")
    local table_keys = {}
    for _, key in ipairs(K.list) do
      table_keys[vim.keycode(key.lhs)] = true
      if key.own == "leader" then
        table_keys[vim.keycode("<LocalLeader>" .. key.lhs)] = true
      end
    end
    table_keys[vim.keycode(K.mouse.click)] = true
    for _, multi in ipairs(K.mouse.multi) do
      for _, lhs in ipairs({ multi.press, multi.drag, multi.release }) do
        table_keys[vim.keycode(lhs)] = true
      end
    end
    for _, lhs in ipairs(diff_mode_keys) do
      table_keys[vim.keycode(lhs)] = true
    end
    local untabled = {}
    for _, key in ipairs(keys) do
      if not table_keys[vim.keycode(key.lhs)] then
        untabled[#untabled + 1] = ("%s (%s)"):format(key.lhs, key.where)
      end
    end
    table.sort(untabled)
    -- The other way: a key of the table the file's own buffer gets (`own`), as typed or after
    -- <LocalLeader>, that is not mapped there.
    local own_mapped = {}
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufs.own, "n")) do
      if vim.startswith(map.desc or "", "duet: ") then
        own_mapped[vim.keycode(map.lhs)] = true
      end
    end
    local unmapped = {}
    for _, key in ipairs(K.list) do
      if key.own then
        local lhs = key.own == "typed" and key.lhs or ("<LocalLeader>" .. key.lhs)
        if not own_mapped[vim.keycode(lhs)] then
          unmapped[#unmapped + 1] = lhs
        end
      end
    end
    table.sort(unmapped)
    return {
      untabled = untabled,
      unmapped = unmapped,
      own = vim.bo[bufs.own].buftype == "" and not vim.startswith(vim.api.nvim_buf_get_name(bufs.own), "duet://"),
      scratch = vim.bo[bufs.scratch].buftype,
      seen = vim.tbl_map(function(lhs)
        return seen[vim.keycode(lhs)] or false
      end, { "q", "<LeftRelease>", "<2-LeftMouse>", "<LocalLeader>a", "<LocalLeader>q", "]c" }),
      missed = missed,
    }
  ]],
    { DIFF_MODE_KEYS }
  )
  -- The three kinds of buffer, and keys of each found.
  eq({ got.own, got.scratch, got.seen }, { true, "nofile", { true, true, true, true, true, true } })
  eq(got.missed, {})
  eq(got.untabled, {})
  eq(got.unmapped, {})
end

return T
