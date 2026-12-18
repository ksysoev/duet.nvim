-- JSON that keeps the order of an object's keys (duet.agents.opencode.ordered): decode() records
-- it, set() and remove() change it, encode() writes it.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function ordered()
  return require("duet.agents.opencode.ordered")
end

T["decode() then encode()"] = MiniTest.new_set()

local round_trips = {
  { name = "top-level keys", text = '{"z":1,"a":2,"m":3}' },
  { name = "nested objects", text = '{"p":{"*":"ask","bash":{"*":"ask","git *":"allow"},"edit":"deny"}}' },
  { name = "objects in lists", text = '[{"b":1,"a":2},[{"d":3,"c":4}]]' },
  { name = "empty object and list, null", text = '{"o":{},"l":[],"n":null}' },
  { name = "numbers and booleans", text = '{"i":3,"f":1.5,"neg":-2,"t":true,"no":false}' },
  { name = "escapes in keys and strings", text = '{"a\\"b":"c\\\\d","u":"é\\n"}' },
  { name = "a top-level scalar", text = '"x"' },
  { name = "a top-level list", text = '[1,"two",null]' },
  { name = "an empty object", text = "{}" },
}

for _, case in ipairs(round_trips) do
  T["decode() then encode()"][case.name] = function()
    local value, err = ordered().decode(case.text)
    eq(err, nil)
    eq(vim.json.decode(ordered().encode(value)), vim.json.decode(case.text))
  end
end

T["decode() then encode()"]["keeps the text when it has no escapes"] = function()
  local text = '{"z":[{"b":1,"a":{"y":null,"x":{}}}],"*":"ask","bash":"allow","edit":"deny","read":"allow"}'
  eq(ordered().encode((ordered().decode(text))), text)
end

T["decode() then encode()"]["drops whitespace"] = function()
  eq(ordered().encode((ordered().decode(' {\n "b" : [ 1 , 2 ] ,\t"a" : { } }\r\n'))), '{"b":[1,2],"a":{}}')
end

T["decode()"] = MiniTest.new_set()

T["decode()"]["gives what vim.json.decode gives"] = function()
  local text = '{"a":{"b":[1,{"c":null}],"d":{}},"e":"f"}'
  local value = ordered().decode(text)
  eq(value, vim.json.decode(text))
  eq(value.a.b[2].c, vim.NIL)
  eq(getmetatable(value.a.d), getmetatable(vim.empty_dict()))
end

T["decode()"]["a key given twice: its first place, its last value"] = function()
  local value = ordered().decode('{"a":1,"b":2,"a":3}')
  eq(ordered().encode(value), '{"a":3,"b":2}')
end

T["decode()"]["refuses what is not JSON, with vim.json.decode's error"] = function()
  local value, err = ordered().decode("{ // c\n}")
  eq(value, nil)
  eq(type(err), "string")
end

T["set()"] = MiniTest.new_set()

T["set()"]["a key it has keeps its place, a new one goes last"] = function()
  local value = assert(ordered().decode('{"b":1,"a":2}'))
  ordered().set(value, "c", 3)
  ordered().set(value, "b", 4)
  eq(ordered().encode(value), '{"b":4,"a":2,"c":3}')
end

T["set()"]["gives a table of its own an order"] = function()
  local value = {}
  ordered().set(value, "z", 1)
  ordered().set(value, "a", 2)
  eq(ordered().encode(value), '{"z":1,"a":2}')
end

T["remove()"] = MiniTest.new_set()

T["remove()"]["drops the key and its place: set() then puts it last"] = function()
  local value = assert(ordered().decode('{"edit":"allow","*":"ask","read":"allow"}'))
  ordered().remove(value, "edit")
  eq(ordered().encode(value), '{"*":"ask","read":"allow"}')
  ordered().set(value, "edit", "deny")
  eq(ordered().encode(value), '{"*":"ask","read":"allow","edit":"deny"}')
end

T["remove()"]["leaves an empty object an object"] = function()
  local value = assert(ordered().decode('{"p":{"edit":"allow"}}'))
  ordered().remove(value.p, "edit")
  eq(ordered().encode(value), '{"p":{}}')
end

T["encode()"] = MiniTest.new_set()

T["encode()"]["a table with no order: as vim.json.encode shapes it, an object's keys sorted"] = function()
  eq(
    ordered().encode({ z = 1, a = { 2, 3 }, m = { y = true, b = vim.NIL } }),
    '{"a":[2,3],"m":{"b":null,"y":true},"z":1}'
  )
  eq(ordered().encode({}), "[]")
  eq(ordered().encode(vim.empty_dict()), "{}")
end

T["encode()"]["a key set by plain assignment comes after the ordered ones, sorted"] = function()
  local value = assert(ordered().decode('{"z":1}'))
  value.b, value.a = 2, 3
  eq(ordered().encode(value), '{"z":1,"a":3,"b":2}')
end

return T
