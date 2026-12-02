-- A minimal bridge with the fail-open policy (bridge/hook.lua's), for the boot module's
-- acceptance tests: `nvim -l tests/e2e/fixtures/open_bridge.lua`. It boots with
-- `fail_open = true`, writes "connected" to stdout once it has, and exits 0. A failure at
-- start exits 0 with nothing written.

local dir = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(dir)))
local boot = dofile(root .. "/bridge/boot.lua")

local bridge = boot.start({ fail_open = true })
io.write("connected\n")
io.flush()
bridge:shutdown(0, "done")
bridge:run()
