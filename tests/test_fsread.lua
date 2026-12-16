local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality
local fsread = require("duet.fsread")

local T = MiniTest.new_set()

local function tmp(rel, content)
  local root = h.tmp_dir()
  if content then
    h.write_file(root, rel, content)
  end
  return root, root .. "/" .. rel
end

T["read()"] = MiniTest.new_set()

T["read()"]["the text of a regular file, empty included"] = function()
  local _, path = tmp("a.txt", "one\ntwo\n")
  eq({ fsread.read(path) }, { "one\ntwo\n" })
  local _, empty = tmp("e.txt", "")
  eq({ fsread.read(empty) }, { "" })
end

T["read()"]["a file larger than one chunk"] = function()
  local text = string.rep("x", 200000)
  local _, path = tmp("big.txt", text)
  eq(fsread.read(path) == text, true)
end

T["read()"]["a missing path, and a path under a regular file: ENOENT"] = function()
  local root, file = tmp("a.txt", "x")
  local text, err, code = fsread.read(root .. "/nope")
  eq({ text, code }, { nil, "ENOENT" })
  eq(type(err) == "string" and err:find(root, 1, true), nil)
  eq({ select(3, fsread.read(file .. "/below")) }, { "ENOENT" })
end

T["read()"]["a directory: EISDIR"] = function()
  local root = tmp("d/a.txt", "x")
  eq({ fsread.read(root .. "/d") }, { nil, "is a directory", "EISDIR" })
end

T["read()"]["a FIFO and a symlink to one: ENOTFILE, without a writer"] = function()
  local root = h.tmp_dir()
  h.run({ "mkfifo", root .. "/f" })
  assert(vim.uv.fs_symlink(root .. "/f", root .. "/l"))
  eq({ fsread.read(root .. "/f") }, { nil, "not a regular file", "ENOTFILE" })
  eq({ fsread.read(root .. "/l") }, { nil, "not a regular file", "ENOTFILE" })
end

T["read()"]["a socket: ENOTFILE"] = function()
  local path = h.tmp_dir() .. "/s"
  local pipe = assert(vim.uv.new_pipe(false))
  assert(pipe:bind(path))
  local got = { fsread.read(path) }
  pipe:close()
  eq(got, { nil, "not a regular file", "ENOTFILE" })
end

T["read()"]["a device: ENOTFILE"] = function()
  eq({ fsread.read("/dev/zero") }, { nil, "not a regular file", "ENOTFILE" })
end

T["read()"]["an unreadable file: luv's reason without the path"] = function()
  if vim.uv.getuid() == 0 then
    return MiniTest.skip("root reads anything")
  end
  local _, path = tmp("a.txt", "x")
  assert(vim.uv.fs_chmod(path, 0))
  local text, err, code = fsread.read(path)
  eq({ text, err, code }, { nil, "EACCES: permission denied", nil })
end

T["text_lines()"] = MiniTest.new_set()

T["text_lines()"]["strips a BOM"] = function()
  eq(fsread.text_lines("\239\187\191a\nb"), { "a", "b" })
end

T["text_lines()"]["reads an all-CRLF text as LF"] = function()
  eq(fsread.text_lines("a\r\nb\r\n"), { "a", "b" })
end

T["text_lines()"]["leaves a mixed text as it is"] = function()
  eq(fsread.text_lines("a\r\nb\nc"), { "a\r", "b", "c" })
end

T["text_lines()"]["a final newline ends the last line"] = function()
  eq(fsread.text_lines("a\nb\n"), { "a", "b" })
  eq(fsread.text_lines(""), {})
end

return T
