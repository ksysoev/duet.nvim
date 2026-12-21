---@brief Context providers `{function}` and `{class}`: a reference to the function or class
--- at the cursor, found with Treesitter: the innermost node at the cursor whose type is in
--- `M.FUNCTION_TYPES` or `M.CLASS_TYPES`, common node types of the usual languages' parsers.
--- Without a parser for the buffer's language they are empty, and say why.

local M = {}

-- Node types of functions and methods, across common parsers (Lua, Python, JavaScript and
-- TypeScript, Go, Rust, C and C++, Java, Ruby, …).
M.FUNCTION_TYPES = {
  function_declaration = true,
  function_definition = true,
  local_function = true,
  function_item = true,
  function_expression = true,
  arrow_function = true,
  generator_function_declaration = true,
  method_declaration = true,
  method_definition = true,
  constructor_declaration = true,
  func_literal = true,
  lambda = true,
  lambda_expression = true,
  method = true,
  singleton_method = true,
}

-- Node types of classes and the like (structs, enums, interfaces, traits, modules).
M.CLASS_TYPES = {
  class = true,
  class_declaration = true,
  class_definition = true,
  class_specifier = true,
  struct_specifier = true,
  struct_item = true,
  enum_item = true,
  trait_item = true,
  impl_item = true,
  interface_declaration = true,
  enum_declaration = true,
  record_declaration = true,
  object_declaration = true,
  module = true,
  type_spec = true,
  enum_specifier = true,
  union_specifier = true,
  abstract_class_declaration = true,
}

-- C and C++ give a use of a type (`struct point *p;`, `struct point;`) the type of its
-- definition: of these, only a node with a body defines one.
local NEEDS_BODY = { struct_specifier = true, union_specifier = true, enum_specifier = true, class_specifier = true }

---Whether `node`, of a type in a type list, is a definition rather than a use of one.
---@param node TSNode
---@return boolean
local function defines(node)
  return not NEEDS_BODY[node:type()] or node:field("body")[1] ~= nil
end

---The innermost node at the cursor whose type is in `types`. The tree's root never counts:
---a parser's root may share a type with a class (Python's `module`).
---@param ctx duet.Context
---@param types table<string, boolean>
---@return TSNode|nil node
---@return string|nil why there is none
local function enclosing(ctx, types)
  local buf = ctx.buf
  local parser = vim.treesitter.get_parser(buf, nil, { error = false })
  if not parser then
    local filetype = vim.bo[buf].filetype
    return nil, ("no Treesitter parser for %s"):format(filetype ~= "" and filetype or "this buffer")
  end
  -- get_node() reads the trees the parser has: parse the cursor's line as it is now, code
  -- injected there (a Markdown code block, a Vue script) included, and look in the innermost
  -- language at the cursor.
  local row = ctx.cursor[1] - 1
  parser:parse({ row, row + 1 })
  local node = vim.treesitter.get_node({ bufnr = buf, pos = { row, ctx.cursor[2] }, ignore_injections = false })
  while node and not (types[node:type()] and defines(node)) do
    node = node:parent()
  end
  if node and not node:parent() then
    return nil
  end
  return node
end

---A provider of a reference to the node of one of `types` at the cursor.
---@param types table<string, boolean>
---@param what string "function" or "class", for the reason it is empty
---@return duet.ContextProvider
local function provider(types, what)
  return function(ctx)
    local context = require("duet.context")
    local path = context.buf_path(ctx.buf)
    if not path then
      return nil
    end
    local node, why = enclosing(ctx, types)
    if not node then
      return nil, why or ("no %s at the cursor"):format(what)
    end
    local start_row, _, end_row, end_col = node:range()
    -- The end is exclusive: a node that ends at column 0 ends on the line before.
    local last = (end_col == 0 and end_row > start_row) and end_row or end_row + 1
    local range = { start_row + 1, last }
    local name_node = node:field("name")[1]
    return {
      text = context.ref(ctx, path, range),
      data = {
        path = context.relpath(ctx, path),
        start_line = range[1],
        end_line = range[2],
        type = node:type(),
        name = name_node and vim.treesitter.get_node_text(name_node, ctx.buf) or nil,
      },
    }
  end
end

---`{function}`: a reference to the lines of the function or method at the cursor.
M["function"] = provider(M.FUNCTION_TYPES, "function")

---`{class}`: a reference to the lines of the class (struct, enum, …) at the cursor.
M.class = provider(M.CLASS_TYPES, "class")

return M
