-- Unit tests of duet.broker's built-in tools: the broker as it loads, in a fresh child Neovim
-- per case. tests/test_broker.lua takes them out to start from an empty broker.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["the built-in tools are listed; duet_ping returns pong with the Neovim version"] = function()
  local got = child.lua([[
    local broker = require("duet.broker")
    local names = vim.tbl_map(function(tool) return tool.name end, broker.list_tools())
    local id = broker.submit("s", "duet_ping", vim.NIL)
    local poll
    _G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end)
    return { names = names, poll = poll, version = tostring(vim.version()) }
  ]])
  eq(
    got.names,
    { "ask_user", "duet_ping", "explain", "get_context", "open_file", "request_review", "review_document", "show" }
  )
  eq(got.poll, { state = "done", result = "pong (Neovim " .. got.version .. ")" })
end

T["open_file, get_context, show, request_review, review_document, explain and ask_user have descriptions and input schemas that encode as JSON objects"] = function()
  local got = child.lua([[
    local out = {}
    for _, tool in ipairs(require("duet.broker").list_tools()) do
      if tool.name ~= "duet_ping" then
        local schema = vim.json.decode(vim.json.encode(tool.input_schema))
        out[tool.name] = {
          described = #(tool.description or "") > 100 and tool.title ~= nil,
          type = schema.type,
          properties = vim.tbl_keys(schema.properties),
          required = schema.required,
        }
        table.sort(out[tool.name].properties)
      end
    end
    return out
  ]])
  eq(got, {
    open_file = {
      described = true,
      type = "object",
      properties = { "end_line", "focus", "line", "path" },
      required = { "path" },
    },
    get_context = { described = true, type = "object", properties = { "include" } },
    show = {
      described = true,
      type = "object",
      properties = { "content", "filetype", "focus", "path", "reuse", "title" },
      required = { "title" },
    },
    request_review = {
      described = true,
      type = "object",
      properties = { "against", "base", "description", "files", "staged", "untracked" },
    },
    review_document = { described = true, type = "object", properties = { "content", "path", "title" } },
    explain = {
      described = true,
      type = "object",
      properties = { "against", "base", "groups", "overview", "read_only", "staged", "title", "untracked" },
      required = { "title", "overview", "groups" },
    },
    ask_user = { described = true, type = "object", properties = { "questions" }, required = { "questions" } },
  })
end

T["explain's read_only is a boolean, and the tool has no purpose"] = function()
  local got = child.lua([[
    for _, tool in ipairs(require("duet.broker").list_tools()) do
      if tool.name == "explain" then
        local props = tool.input_schema.properties
        return { props.read_only.type, props.purpose == nil, tool.description:find("purpose", 1, true) == nil }
      end
    end
  ]])
  eq(got, { "boolean", true, true })
end

T["the review prompt is listed and asks for the review loop"] = function()
  local got = child.lua([[
    local broker = require("duet.broker")
    return { broker.list_prompts(), broker.get_prompt("review") }
  ]])
  eq(got[1], {
    {
      name = "explain",
      title = "Explain",
      description = "Explain changes to the user with the explain tool: ordered, grouped steps; a pull request read-only.",
      arguments = {
        {
          name = "what",
          description = 'What to present, e.g. "the last commit" or "PR 123" (default: the uncommitted changes).',
          required = false,
        },
      },
    },
    {
      name = "review",
      title = "Review loop",
      description = "Ask for the user's review of the current changes and apply it until they approve.",
    },
  })
  eq(
    got[2],
    "Call request_review for the current changes, apply every annotation, then call it again until there are none. "
      .. "If the user closes the review without comments, stop and ask them how to go on."
  )
end

T["the tools load nothing until they are called"] = function()
  eq(
    child.lua_get([[{
        package.loaded["duet.tools.open_file"] ~= nil,
        package.loaded["duet.tools.get_context"] ~= nil,
        package.loaded["duet.tools.show"] ~= nil,
        package.loaded["duet.show"] ~= nil,
        package.loaded["duet.tools.request_review"] ~= nil,
        package.loaded["duet.tools.review_document"] ~= nil,
        package.loaded["duet.tools.explain"] ~= nil,
        package.loaded["duet.review.session"] ~= nil,
      }]]),
    { false, false, false, false, false, false, false, false }
  )
end

T["the specs load on the registry's first use, and no feature with them"] = function()
  eq(
    child.lua([[
      local broker = require("duet.broker")
      local loaded = package.loaded["duet.broker.builtin"] ~= nil
      broker.list_prompts()
      return {
        loaded,
        package.loaded["duet.broker.builtin"] ~= nil,
        package.loaded["duet.tools.request_review"] ~= nil,
        package.loaded["duet.config"] ~= nil,
      }
    ]]),
    { false, true, false, false }
  )
end

T["a tool registered before the first list replaces the built-in one of its name"] = function()
  eq(
    child.lua([[
      local broker = require("duet.broker")
      broker.register_tool({ name = "show", title = "mine", handler = function() end })
      for _, tool in ipairs(broker.list_tools()) do
        if tool.name == "show" then
          return tool.title
        end
      end
    ]]),
    "mine"
  )
end

-- tests/fixtures/broker_builtin.json is the broker's lists as they were before the specs moved
-- to duet.broker.builtin (#245). A deliberate change to a built-in tool or prompt updates it:
-- `nvim --clean -l` a script that prepends this checkout to the rtp and writes
-- vim.json.encode({ tools = broker.list_tools(), prompts = broker.list_prompts() }), then `jq -S .`.
T["the tools and prompts listed are the recorded ones"] = function()
  local got = child.lua([[
    local broker = require("duet.broker")
    local want = vim.json.decode(table.concat(vim.fn.readfile("tests/fixtures/broker_builtin.json"), "\n"))
    local listed = vim.json.decode(vim.json.encode({ tools = broker.list_tools(), prompts = broker.list_prompts() }))
    return { want = want, listed = listed }
  ]])
  eq(#got.listed.tools, 8)
  eq(got.listed, got.want)
end

return T
