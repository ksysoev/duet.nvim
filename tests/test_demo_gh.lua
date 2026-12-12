-- demo/gh.lua and demo/gh/calls.lua: the demo's fake gh. The pure parts (which commands it lets
-- through, a call's lookup, gh.json), then the script itself: record through a stand-in for the
-- real gh, save, replay, a refused write and an unknown command, and the check of unused calls.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

---@type demo.gh.Calls
local calls = dofile("demo/gh/calls.lua")

local T = MiniTest.new_set()

T["check"] = MiniTest.new_set({
  parametrize = {
    -- The reads it lets through.
    { "pr view", { "pr", "view", "572", "--json", "title,body,baseRefName" }, nil },
    { "pr diff", { "pr", "diff", "572" }, nil },
    { "pr diff with a repo", { "pr", "diff", "572", "-R", "ksysoev/duet.nvim" }, nil },
    { "pr checks", { "pr", "checks", "572" }, nil },
    { "pr list", { "pr", "list" }, nil },
    { "issue view", { "issue", "view", "563" }, nil },
    { "repo view", { "repo", "view", "--json", "defaultBranchRef" }, nil },
    { "api GET by default", { "api", "repos/{owner}/{repo}/pulls/572/files" }, nil },
    { "api -X GET with fields", { "api", "-X", "GET", "search/issues", "-f", "q=x" }, nil },
    { "api --method=get", { "api", "--method=get", "repos/o/r/pulls/1" }, nil },
    { "graphql query", { "api", "graphql", "-f", "query={ viewer { login } }" }, nil },
    { "--version", { "--version" }, nil },
    -- What it refuses.
    { "pr review", { "pr", "review", "572", "--comment", "-b", "x" }, "is not a read" },
    { "pr comment", { "pr", "comment", "572", "--body", "x" }, "is not a read" },
    { "pr merge", { "pr", "merge", "572" }, "is not a read" },
    { "pr checkout", { "pr", "checkout", "572" }, "is not a read" },
    { "issue create", { "issue", "create", "-t", "x" }, "is not a read" },
    { "auth status", { "auth", "status" }, "is not a read" },
    { "no command", {}, "is not a read" },
    { "api -X POST", { "api", "-X", "POST", "repos/o/r/pulls/1/reviews" }, "is a POST, a write" },
    { "api -XPOST", { "api", "-XPOST", "repos/o/r/pulls/1/reviews" }, "is a POST, a write" },
    { "api --method PATCH", { "api", "--method", "PATCH", "repos/o/r/pulls/1" }, "is a PATCH, a write" },
    { "api with a field", { "api", "repos/o/r/pulls/1/reviews", "-f", "event=COMMENT" }, "is a POST, a write" },
    { "api with -F joined", { "api", "repos/o/r/issues/1/comments", "-Fbody=x" }, "is a POST, a write" },
    { "api with --raw-field=", { "api", "repos/o/r/issues/1/comments", "--raw-field=body=x" }, "a write" },
    { "api with --input", { "api", "repos/o/r/pulls/1/reviews", "--input", "-" }, "sends a body read" },
    { "graphql mutation", { "api", "graphql", "-f", "query=mutation { x }" }, "GraphQL mutation" },
    { "pr view --web", { "pr", "view", "572", "--web" }, "opens a browser" },
    { "combined -iXPOST", { "api", "-iXPOST", "repos/o/r/issues/1/comments" }, "combines short flags" },
    { "combined -iX PUT", { "api", "-iX", "PUT", "repos/o/r/pulls/572/merge" }, "combines short flags" },
    { "combined -ifbody=x", { "api", "-ifbody=x", "repos/o/r/issues/1/comments" }, "combines short flags" },
    {
      "graphql as a value, not the endpoint",
      { "api", "-X", "DELETE", "repos/o/r/git/refs/heads/x", "--jq", "graphql" },
      "is a DELETE, a write",
    },
    { "graphql query from a file", { "api", "graphql", "-F", "query=@q.graphql" }, "reads a field from a file" },
    { "graphql --input", { "api", "graphql", "--input", "q.json" }, "sends a body read from a file" },
    { "api -X GET with --input", { "api", "-X", "GET", "x", "--input", "-" }, "sends a body read" },
    -- Reads with flags that take a value.
    { "api --jq", { "api", "repos/o/r/pulls/572/files", "--jq", ".[].filename" }, nil },
    { "api -H joined", { "api", "-HAccept:x", "repos/o/r/pulls/572" }, nil },
    { "api --paginate", { "api", "--paginate", "repos/o/r/pulls/572/comments" }, nil },
  },
})

T["redact"] = function()
  local cases = {
    { "a commit author's", '"email":"someone.x+y@example.co.uk","login"', '"email":"<email>","login"' },
    { "a noreply one", "1+a@users.noreply.github.com", "<email>" },
    { "a handle", "by @someone in #12", "by @someone in #12" },
    { "a ref", "HEAD@{1} main@{upstream}", "HEAD@{1} main@{upstream}" },
  }
  for _, c in ipairs(cases) do
    eq({ c[1], calls.redact(c[2]) }, { c[1], c[3] })
  end
end

T["check"]["case"] = function(name, args, want)
  local why = calls.check(args)
  if want == nil then
    eq({ name, why }, { name, nil })
  else
    eq({ name, why ~= nil and why:find(want, 1, true) ~= nil }, { name, true })
  end
end

T["find"] = function()
  local list = {
    { args = { "pr", "view", "1" }, stdout = "a", stderr = "", code = 0 },
    { args = { "pr", "diff", "1" }, stdout = "b", stderr = "", code = 0 },
    { args = { "pr", "view", "1" }, stdout = "c", stderr = "", code = 0 },
  }
  local cases = {
    { "the first unused", { "pr", "view", "1" }, {}, 1 },
    { "the next unused", { "pr", "view", "1" }, { [1] = true }, 3 },
    { "all used: the last", { "pr", "view", "1" }, { [1] = true, [3] = true }, 3 },
    { "other arguments", { "pr", "view", "2" }, {}, nil },
    { "a prefix is not a match", { "pr", "view" }, {}, nil },
  }
  for _, c in ipairs(cases) do
    eq({ c[1], calls.find(list, c[2], c[3]) }, { c[1], c[4] })
  end
end

T["parse and encode"] = function()
  local list = {
    { args = { "pr", "view", "572" }, stdout = 'title:\t"x"\n', stderr = "warn\n", code = 0 },
    { args = { "pr", "diff", "9" }, stdout = "", stderr = "no pull requests found\n", code = 1 },
  }
  eq(calls.parse(calls.encode(list)), list)
  eq(calls.parse(calls.encode({})), {})
  local cases = {
    { "not JSON", "{", "not an object with a list `calls`" },
    { "no calls", "{}", "not an object with a list `calls`" },
    {
      "a bad call",
      '{"calls":[{"args":["x"],"stdout":"","stderr":""}]}',
      "call 1: not { args, stdout, stderr, code }",
    },
    { "a bad argument", '{"calls":[{"args":[1],"stdout":"","stderr":"","code":0}]}', "call 1: not" },
  }
  for _, c in ipairs(cases) do
    local got, err = calls.parse(c[2])
    eq({ c[1], got, (err or ""):find(c[3], 1, true) ~= nil }, { c[1], nil, true })
  end
end

-- --- the script --------------------------------------------------------------------------------

---Run demo/gh.lua with `args` (nvim -l).
---@param args string[]
---@return vim.SystemCompleted
local function run(args)
  local cmd = { vim.v.progpath, "--clean", "-l", "demo/gh.lua" }
  vim.list_extend(cmd, args)
  return vim.system(cmd, { text = true }):wait()
end

---@param path string
---@return string
local function read(path)
  return table.concat(vim.fn.readfile(path, "b"), "\n")
end

---A directory for the fake, its config, and a stand-in for the real gh that prints its arguments
---and exits 3 for `pr view 404`.
---@return string dir
---@return string err the error file
local function fake()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local real = dir .. "/real-gh"
  vim.fn.writefile({
    "#!/bin/sh",
    'echo "repo=$GH_REPO args=$*"',
    '[ "$3" = 404 ] && { echo "not found" >&2; exit 3; }',
    "exit 0",
  }, real)
  vim.fn.setfperm(real, "rwx------")
  local err = dir .. "/error"
  vim.fn.writefile(
    { vim.json.encode({ mode = "record", gh = real, repo = "o/r", error = err }) },
    dir .. "/config.json"
  )
  return dir, err
end

T["script: record, save, replay and check"] = function()
  local dir, err = fake()
  local got = run({ "run", dir, "pr", "view", "572", "--json", "title" })
  eq({ got.code, got.stdout }, { 0, "repo=o/r args=pr view 572 --json title\n" })
  got = run({ "run", dir, "pr", "view", "404" })
  eq({ got.code, got.stdout, got.stderr }, { 3, "repo=o/r args=pr view 404\n", "not found\n" })
  eq(vim.uv.fs_stat(err) ~= nil, false)

  local gh_json = dir .. "/gh.json"
  got = run({ "save", dir, gh_json })
  eq({ got.code, got.stdout }, { 0, "2\n" })
  local list = assert(calls.parse(read(gh_json)))
  eq(#list, 2)
  eq({ list[1].args, list[2].code }, { { "pr", "view", "572", "--json", "title" }, 3 })

  vim.fn.writefile({ vim.json.encode({ mode = "replay", calls = gh_json, error = err }) }, dir .. "/config.json")
  -- Nothing replayed yet: the check names both.
  got = run({ "check", dir })
  eq({ got.code, got.stderr:find("2 recorded gh calls were not replayed", 1, true) ~= nil }, { 1, true })
  got = run({ "run", dir, "pr", "view", "404" })
  eq({ got.code, got.stdout, got.stderr }, { 3, "repo=o/r args=pr view 404\n", "not found\n" })
  got = run({ "run", dir, "pr", "view", "572", "--json", "title" })
  eq({ got.code, got.stdout }, { 0, "repo=o/r args=pr view 572 --json title\n" })
  eq(run({ "check", dir }).code, 0)
  eq(vim.uv.fs_stat(err) ~= nil, false)

  -- A read that was not recorded fails the take, named in the error file.
  got = run({ "run", dir, "pr", "view", "573" })
  eq(got.code, 1)
  eq(read(err):find("`gh pr view 573` was not recorded", 1, true) ~= nil, true)
end

T["script: check counts a call replayed once its arguments were"] = function()
  -- Two identical commands side by side may both take the first recorded call.
  local dir, err = fake()
  local one = { args = { "pr", "view", "1" }, stdout = "x\n", stderr = "", code = 0 }
  vim.fn.writefile(vim.split(calls.encode({ one, one }), "\n"), dir .. "/gh.json", "b")
  vim.fn.writefile(
    { vim.json.encode({ mode = "replay", calls = dir .. "/gh.json", error = err }) },
    dir .. "/config.json"
  )
  vim.fn.writefile({ "1", "1" }, dir .. "/used")
  eq(run({ "check", dir }).code, 0)
end

T["script: a write is refused in both modes"] = function()
  for _, mode in ipairs({ "record", "replay" }) do
    local dir, err = fake()
    if mode == "replay" then
      vim.fn.writefile({ calls.encode({}) }, dir .. "/gh.json")
      vim.fn.writefile(
        { vim.json.encode({ mode = "replay", calls = dir .. "/gh.json", error = err }) },
        dir .. "/config.json"
      )
    end
    local got = run({ "run", dir, "api", "-X", "POST", "repos/o/r/pulls/1/reviews", "-f", "event=COMMENT" })
    eq({ mode, got.code, got.stdout }, { mode, 1, "" })
    eq({ mode, got.stderr:find("is a POST, a write", 1, true) ~= nil }, { mode, true })
    eq({ mode, read(err):find("refused: `gh api -X POST", 1, true) ~= nil }, { mode, true })
    -- Nothing reached the real gh, nothing was recorded.
    eq({ mode, vim.uv.fs_stat(dir .. "/record") ~= nil }, { mode, false })
  end
end

return T
