-- Unit tests of duet.tools.common (issue #241): the argument read and check the MCP tool
-- handlers share, and the session a call comes from.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

T["arg()"] = function()
  local common = require("duet.tools.common")
  local cases = {
    { "JSON null is missing", vim.NIL, nil },
    { "nil stays nil", nil, nil },
    { "false is kept", false, false },
    { "a string is kept", "x", "x" },
    { "an empty list is kept", {}, {} },
  }
  for _, case in ipairs(cases) do
    eq({ case[1], common.arg(case[2]) }, { case[1], case[3] })
  end
end

T["check()"] = MiniTest.new_set()

T["check()"]["checks each argument against its spec"] = function()
  local common = require("duet.tools.common")
  local specs = {
    { name = "name", kind = "string", required = true, non_empty = true, desc = "a non-empty string" },
    { name = "note", kind = "string" },
    { name = "flag", kind = "boolean" },
    { name = "files", kind = "strings" },
    { name = "paths", kind = "strings", non_empty = true, desc = "an array of paths" },
  }
  local cases = {
    { "all valid", { name = "a", note = "", flag = false, files = { "x", "" }, paths = { "p" } }, nil },
    { "only the required one", { name = "a" }, nil },
    { "missing required", {}, "t: name must be a non-empty string" },
    { "null required", { name = vim.NIL }, "t: name must be a non-empty string" },
    { "empty required non-empty", { name = "" }, "t: name must be a non-empty string" },
    { "required of the wrong type", { name = 1 }, "t: name must be a non-empty string" },
    { "a number for a string", { name = "a", note = 3 }, "t: note must be a string" },
    { "a table for a string", { name = "a", note = { "x" } }, "t: note must be a string" },
    { "a string for a boolean", { name = "a", flag = "yes" }, "t: flag must be a boolean" },
    { "a map for a list", { name = "a", files = { a = "x" } }, "t: files must be a list of strings" },
    { "a string for a list", { name = "a", files = "x" }, "t: files must be a list of strings" },
    { "a list with a non-string", { name = "a", files = { "x", 2 } }, "t: files must be a list of strings" },
    { "a list with an empty string", { name = "a", paths = { "" } }, "t: paths must be an array of paths" },
    { "the first bad argument wins", { name = "a", note = 1, flag = 1 }, "t: note must be a string" },
  }
  for _, case in ipairs(cases) do
    local values, err = common.check("t", case[2], specs)
    eq({ case[1], err }, { case[1], case[3] })
    eq({ case[1], values == nil }, { case[1], case[3] ~= nil })
  end
end

T["check()"]["gives the values by name, null as nil"] = function()
  local common = require("duet.tools.common")
  local cases = {
    { "nulls", { a = vim.NIL, b = vim.NIL, c = vim.NIL }, {} },
    { "values", { a = "x", b = true, c = { "y" } }, { a = "x", b = true, c = { "y" } } },
    { "an empty list", { c = {} }, { c = {} } },
    { "arguments not in the spec are left out", { a = "x", z = 1 }, { a = "x" } },
  }
  local specs = { { name = "a", kind = "string" }, { name = "b", kind = "boolean" }, { name = "c", kind = "strings" } }
  for _, case in ipairs(cases) do
    eq({ case[1], common.check("t", case[2], specs) }, { case[1], case[3] })
  end
end

T["check()"]["takes nil or null arguments as none"] = function()
  local common = require("duet.tools.common")
  -- Wrapped: a nil in the list itself would end ipairs before the first case.
  for _, case in ipairs({ { nil }, { vim.NIL } }) do
    local args = case[1]
    eq(common.check("t", args, { { name = "a", kind = "string" } }), {})
    eq(
      { common.check("t", args, { { name = "a", kind = "string", required = true } }) },
      { nil, "t: a must be a string" }
    )
  end
end

T["session()"] = function()
  local common = require("duet.tools.common")
  local terminal = require("duet.terminal")
  local session = { root = "/work/project" }
  local original_get, original_root = terminal.get, terminal.root
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  terminal.get = function(id)
    return id == "known" and session or nil
  end
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored after the case
  terminal.root = function()
    return "/current/root"
  end
  local cases = {
    { "known, strict", { session_id = "known" }, "strict", { "/work/project", session } },
    { "known, fallback", { session_id = "known" }, "fallback", { "/work/project", session } },
    { "unknown, fallback", { session_id = "other" }, "fallback", { "/current/root" } },
    { "no request, fallback", nil, "fallback", { "/current/root" } },
    {
      "unknown, strict",
      { session_id = "other" },
      "strict",
      { nil, nil, "t: the agent's session is unknown to duet" },
    },
    { "no request, strict", nil, "strict", { nil, nil, "t: the agent's session is unknown to duet" } },
  }
  local ok, err = pcall(function()
    for _, case in ipairs(cases) do
      eq({ case[1], { common.session(case[2], case[3], "t") } }, { case[1], case[4] })
    end
  end)
  terminal.get, terminal.root = original_get, original_root
  assert(ok, err)
end

T["review_spec()"] = MiniTest.new_set({
  parametrize = {
    { "none: the uncommitted changes with untracked files", vim.NIL, { cwd = "/r", untracked = true } },
    {
      "refs, staged and no untracked files",
      { base = "main", against = "HEAD", staged = true, untracked = false },
      { cwd = "/r", base = "main", against = "HEAD", staged = true, untracked = false },
    },
    { "empty refs are missing", { base = "", against = "" }, { cwd = "/r", untracked = true } },
    { "staged false is missing", { staged = false }, { cwd = "/r", untracked = true } },
    { "a number base", { base = 1 }, false, "t: base must be a string" },
    { "against without base", { against = "HEAD" }, false, "t: against needs base" },
    { "a string untracked", { untracked = "no" }, false, "t: untracked must be a boolean" },
  },
})

T["review_spec()"]["%s"] = function(_, args, want, want_err)
  local spec, err = require("duet.tools.common").review_spec("t", args, "/r")
  -- false: none (a nil would end the parameters).
  eq({ spec or false, err or false }, { want, want_err or false })
end

return T
