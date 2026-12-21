# bridge/AGENTS.md

The bridge processes: what an agent runs to reach the editor. Each is a Lua script run with `nvim -l` (Neovim as a Lua
interpreter, so no Node, Python or Go), talks to the parent editor over msgpack-RPC on `$NVIM`, and calls
`duet.broker` there. The MCP bridge speaks MCP (newline-delimited JSON-RPC) with the agent on stdio; the hook bridge
runs once per agent hook. Read the root `AGENTS.md` first (architecture, conventions) and, for the broker the
bridges call, `lua/duet/AGENTS.md`; this file holds the rules of this directory and of the JSON duet writes. The
details are in each module's header and LuaLS annotations: read them before you change one.

## Module map

Paths are relative to `bridge/`. `tests/test_doc.lua` checks them as it checks the root's map.

```
protocol.lua               -- MCP JSON-RPC over stdio: a decoded message → tool and prompt providers → its response
                           --   (pure); loads lua/duet/utf8.lua with dofile
rpc.lua                    -- the RPC client of the parent editor via $NVIM: broker calls with a deadline, all
                           --   return values, notify, when_idle, closed and on_close
boot.lua                   -- a bridge process's start and end: package.path, log tag, $DUET_SESSION, connect,
                           --   the failure policy (strict or fail open), the main loop, flush, cquit
call.lua                   -- one broker request in flight: submit, poll with backoff, cancel, withdraw, transport
                           --   errors
mcp.lua                    -- the MCP entry point (`nvim -l bridge/mcp.lua`): stdio framing, the tool and prompt
                           --   providers over boot, rpc and call
hook.lua                   -- the hook entry point (`nvim -l bridge/hook.lua <name> [<payload>]`): payload →
                           --   broker hook → its stdout and exit code; fails open
hook_time.lua              -- a hook's `started`: $DUET_HOOK_TIME when valid, else the bridge's start (pure)
```

## Rules

### Output and modules

- **stdout belongs to the protocol.** The MCP bridge writes protocol lines only; the hook bridge writes only the hook
  result's `stdout`. Never `print`, `io.write` or `io.stdout:write` elsewhere (`tests/test_conventions.lua`'s
  `bridge-stdout`); diagnostics go to the log (`duet.log`, tagged `bridge:<pid>`) or stderr.
- **Few duet modules.** A bridge requires only `duet.log` and (the MCP bridge) `duet.version`, plus what those load.
  Bridge modules load each other with `dofile`, never `require`. Timed checks use luv timers and `vim.defer_fn`, not
  `duet.util`'s `util.poll` (`duet.log` loads `duet.util` only to create a missing log directory).
- **Module lookup.** `boot.lua` puts duet's modules first on `package.path`: `<plugin>/lua` when it holds
  `duet/launch.lua` (a git install: modules that match the bridge, whatever `$DUET_LUA_DIR` the agent's shell
  inherited), else `$DUET_LUA_DIR` (a LuaRocks install). `protocol.lua` finds `duet/utf8.lua` in the same order.
  Change both together.

### RPC to the editor

- **Every exchange has a deadline.** `vim.rpcrequest` cannot be bounded, so a call is an `rpcnotify` answered with an
  `rpcnotify` back and waited for with `vim.wait()`. Keep it that way: an editor that takes the connection but never
  answers must fail the call, not hang the bridge. The deadline is an hrtime, so bridge and editor share a machine.
- **Call the client on the main loop**, never inside a luv callback: schedule first.
- **A call's wait runs the main loop**, so other scheduled work can run inside it. Work that must keep its order or
  must not nest a call inside another goes through `client:when_idle(fn)`. `client:notify()` does not wait.
- **Always pass `chan`** (`client.remote_chan`) to the broker's `submit`: the broker cancels a closed channel's
  requests, and one without `chan` stays until polled or cancelled.
- **A blocked editor does not end a waiting call.** A poll that times out keeps its request and polls again once the
  editor answers (`client:responding()`); only a poll that fails otherwise withdraws it.

Details: `rpc.lua`, `call.lua`.

### Process lifecycle

- **Start with `boot.start{ fail_open? }`** and run `process:run{}`; end with `process:shutdown(code, why)` (the first
  wins). Every exit is `cquit <code>`, never `os.exit()`, so Neovim removes the server socket `nvim -l` listens on.
- **Failure policy.** The MCP bridge is strict: a fatal error goes to stderr (`duet bridge: <msg>`) and the log, exit
  1. A hook fails open: whatever goes wrong (no editor, no hook name, a payload that is not a JSON object, an unknown
  hook, a handler error, a cancel or timeout, a result that is not a hook's, the editor gone, a throw of the script)
  is logged, and the process exits 0 with nothing on stdout or stderr, so the agent goes on as if there were no hook.
- **The MCP bridge** exits 0 when stdin closes (the broker cancels the channel's requests) and 1 when the editor is
  gone, after answering each call in flight with an `isError` result. An editor that does not answer a call in time
  fails that call with `duet: the editor is not responding`; the bridge goes on.
- **The hook `prompt_context` runs on every prompt, and the agent waits for it**: a payload with no `{word}` exits 0
  before `boot.start`, so no editor is asked; the editor decides which names typed are placeholders.
- **Tools only over MCP.** A tool name with the hook prefix `hook:` is refused before any submit, as an unknown tool:
  hooks run through `hook.lua` only.
- **The hook's order**: `hook.lua` passes a time as `started`, so the editor can order the hooks of one agent when
  async hooks arrive out of order. By default it is the bridge's own hrtime, taken first, before it reads the
  payload; that is the process's start, not the event's, and two events a few ms apart can boot their processes in
  the other order. So pi's extension sets `DUET_HOOK_TIME` in each hook process's environment only: the event's time
  on `vim.uv.hrtime()`'s clock (Node's `process.hrtime.bigint()`), taken when the event fires. Any other spawner duet
  writes whose hook processes can run at once should do the same (opencode's plugin runs its status hooks one at a time). The
  bridge uses it when it is valid and not later than its own start, else its start (`hook_time.lua`). Hooks the agent runs itself (Claude, Codex, Copilot, Kiro) have none.

Details: `boot.lua`, `mcp.lua`, `hook.lua`, `hook_time.lua`.

### MCP protocol

- **`protocol.lua` stays pure**: no stdin, stdout or editor; `mcp.lua` holds the I/O. So it runs in any Neovim,
  `nvim -l` included. It registers no module: it loads `duet/utf8.lua` with `dofile`.
- A tool call answers through `respond`, now or later, exactly once; **a cancelled call gets no response**. A failed
  tool is an `isError` result; a JSON-RPC error (e.g. an unknown tool or prompt, `INVALID_PARAMS`) is for the
  protocol's own failures.
- Follow the MCP specification the module names; check it when you change a method.

Details: `protocol.lua` (the provider classes and `Server`).

### JSON duet writes

- **Every JSON text duet writes is valid UTF-8**, as `vim.json.encode` passes invalid bytes through. Text that may be
  lossy (comments, protocol messages) is repaired (`utf8.encode`: U+FFFD, keys included). A value that must stay
  byte-exact, such as a path, is refused with an error that names it (`utf8.find_invalid`), never silently changed.
- `lua/duet/utf8.lua` stays pure and dependency-free: the bridge loads it too.

Details: `lua/duet/utf8.lua` (header: who repairs, who refuses).

## Testing

- Unit tests: `tests/test_protocol.lua` (pure), `tests/test_hook_time.lua` (pure), `tests/test_bridge_rpc.lua`,
  `tests/test_utf8.lua`. The real bridges against a child editor: `tests/e2e/test_bridge.lua` and `tests/e2e/test_hook.lua`, through
  `e.start_bridge()` and `e.start_hook()` (`tests/e2e/helpers.lua`); `bridge:assert_clean()` fails on a stdout line
  that is not JSON-RPC.
