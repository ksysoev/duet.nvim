---@brief Opening links with a mouse click in duet terminals, and its health report. Part
--- of |duet-links|.

local M = {}

---The drag and release keys that go with a press `lhs`, such as `<C-LeftDrag>` and
---`<C-LeftRelease>` for `<C-LeftMouse>`, its button (`"Left"`) and click count (`""`, or
---`"2-"` for a double click, whose drag and release carry it too). Nil for a key that is
---not a mouse button press.
---@param lhs string
---@return { drag: string, release: string, button: string, count: string }|nil
function M.click_keys(lhs)
  local mods, button = vim.fn.keytrans(vim.keycode(lhs)):match("^<(.-)(%u%l+)Mouse>$")
  -- One key: `<Space><LeftMouse>` is two.
  if not mods or mods:find("[<>]") then
    return nil
  end
  return {
    drag = ("<%s%sDrag>"):format(mods, button),
    release = ("<%s%sRelease>"):format(mods, button),
    button = button,
    count = mods:match("%d%-") or "",
  }
end

---The double, triple and quadruple clicks of a mouse button press `lhs` without a count:
---`<2-C-LeftMouse>`, `<3-C-LeftMouse>` and `<4-C-LeftMouse>` for `<C-LeftMouse>`.
---Neovim counts clicks at the same place whatever the modifiers, so a CTRL-click right
---after a plain click there is `<2-C-LeftMouse>`; it counts up to 4. Empty for a key
---that is not a press, or already has a count.
---@param lhs string
---@return string[]
function M.counted_clicks(lhs)
  local keys = M.click_keys(lhs)
  if not keys or keys.count ~= "" then
    return {}
  end
  local name = vim.fn.keytrans(vim.keycode(lhs)):sub(2)
  return { "<2-" .. name, "<3-" .. name, "<4-" .. name }
end

-- The drag and release keys mapped for the rest of a click that click() kept, by buffer,
-- and the autocommand that forgets them when the buffer is wiped first.
---@type table<integer, { keys: string[], autocmd: integer }>
local kept = {}

---Remove the mappings keep_rest() made in `buf`.
---@param buf integer
local function end_kept(buf)
  local entry = kept[buf]
  if not entry then
    return
  end
  kept[buf] = nil
  pcall(vim.api.nvim_del_autocmd, entry.autocmd)
  for _, key in ipairs(entry.keys) do
    pcall(vim.keymap.del, { "t", "n" }, key, { buffer = buf })
  end
end

---The terminal buffers where the rest of a click is being kept: its press was the agent's or
---a link's, and its drag and release are mapped until the release comes (see keep_rest()).
---@return integer[]
function M.kept_buffers()
  return vim.tbl_keys(kept)
end

---Keep the rest of a click whose press click() kept, in terminal `buf` (only a duet
---terminal: a click from another window leaves its buffer alone): map its drag and
---release, with and without the modifiers (they may be let go first), until a release
---comes. The agent then gets no release without its press, and a drag does not leave
---Terminal mode. Keys mapped in `terminal.keys` keep their action.
---@param buf integer
---@param lhs string the press
local function keep_rest(buf, lhs)
  end_kept(buf)
  local keys = M.click_keys(lhs)
  if not keys then
    return
  end
  local plain = assert(M.click_keys(("<%s%sMouse>"):format(keys.count, keys.button)))
  local skip = {}
  for other in pairs(require("duet.terminal.keys").bound()) do
    skip[vim.keycode(other)] = true
  end
  local mapped = {}
  for _, key in ipairs({ keys.drag, keys.release, plain.drag, plain.release }) do
    if not skip[vim.keycode(key)] then
      skip[vim.keycode(key)] = true
      local ends = key == keys.release or key == plain.release
      vim.keymap.set({ "t", "n" }, key, function()
        if ends then
          end_kept(buf)
        end
      end, { buffer = buf, desc = "duet: the rest of a click kept for a file link" })
      mapped[#mapped + 1] = key
    end
  end
  -- A buffer wiped before the release, such as a stopped session's terminal, takes its
  -- mappings with it.
  local autocmd = vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    desc = "duet: forget the rest of a click kept for a file link",
    callback = function()
      kept[buf] = nil
    end,
  })
  kept[buf] = { keys = mapped, autocmd = autocmd }
end

---A mouse button key split up: `<C-2-LeftRelease>` is `{ mods = "C-", button = "Left",
---kind = "Release", count = 2 }`. Nil for another key.
---@param key string raw key code
---@return { mods: string, button: string, kind: string, count: integer }|nil
local function mouse_key(key)
  local name = vim.fn.keytrans(key)
  for _, kind in ipairs({ "Mouse", "Drag", "Release" }) do
    local mods, button = name:match("^<(.-)(%u%l+)" .. kind .. ">$")
    if mods and not mods:find("[<>]") then
      return {
        mods = (mods:gsub("%d%-", "")),
        button = button,
        kind = kind,
        count = tonumber(mods:match("(%d)%-")) or 1,
      }
    end
  end
  return nil
end

local multiclick_ns = vim.api.nvim_create_namespace("duet.links.multiclick")

---@class duet.links.Multiclick the double or triple click keep_multiclick() keeps
---@field button string its button, e.g. "Left"
---@field mods string its modifiers without the count, e.g. "C-"
---@field last integer the count of its last press
---@field at integer when that press came (|vim.uv.hrtime()|)
---@field pos table where the first press was (|getmousepos()|)
---@field in_press boolean between a press it keeps and that press's release
---@field buf integer the buffer current at the click: the duet terminal clicked, or the
---buffer of the window the click came from (through duet's global mapping)
---@field taken? { count: integer } the press a mapping took last; unless that mapping is
---click() for it (see take_multiclick()), the next key ends the click

---@type duet.links.Multiclick|nil
local multi

---Stop keeping a double or triple click.
local function end_multiclick()
  multi = nil
  vim.on_key(nil, multiclick_ns)
end

---Keep `press`, the next press of click `m`, with its drag and release.
---@param m duet.links.Multiclick
---@param press { count: integer }
local function keep_press(m, press)
  m.in_press, m.taken, m.last, m.at = true, nil, press.count, vim.uv.hrtime()
end

---Whether press `k` goes on from the last one of click `m`: Neovim counts up to 4, then
---from 1 again for a press at the same place soon after, as for a new click anywhere.
---@param m duet.links.Multiclick
---@param k { count: integer }
---@return boolean
local function next_press(m, k)
  if k.count == m.last + 1 then
    return true
  end
  local now = vim.fn.getmousepos()
  return m.last == 4
    and k.count == 1
    and (vim.uv.hrtime() - m.at) / 1e6 <= vim.o.mousetime
    and now.screenrow == m.pos.screenrow
    and now.screencol == m.pos.screencol
end

---Keep the rest of a double or triple click whose first press click() handled: drop its
---next presses (`<C-2-LeftMouse>`, …) and their drags and releases, with or without the
---modifiers. Otherwise, where the terminal stays in Terminal mode, the agent gets them.
---A press a mapping takes, such as duet's own `<2-C-LeftMouse>`, is not dropped: the
---mapping runs, and click() keeps it (see take_multiclick()). Another key typed, such as
---a new single click, ends it.
---@param lhs string the press click() handled
local function keep_multiclick(lhs)
  local first = mouse_key(vim.keycode(lhs))
  if not first or first.kind ~= "Mouse" then
    return
  end
  multi = {
    button = first.button,
    mods = first.mods,
    last = first.count,
    at = vim.uv.hrtime(),
    pos = vim.fn.getmousepos(),
    buf = vim.api.nvim_get_current_buf(),
    in_press = false,
  }
  vim.on_key(function(key, typed)
    if typed == "" or not multi then
      return nil -- not typed, e.g. keys a mapping or the code that opened the link fed
    end
    if multi.taken then
      -- Another mapping than duet's click took the last press: that ended the click.
      end_multiclick()
      return nil
    end
    -- What was typed tells the click; `key` differs when a mapping took it, such as the
    -- release keep_rest() mapped, and such keys are left alone.
    local k = mouse_key(typed)
    if k and k.button == multi.button and k.kind ~= "Mouse" then
      if key == typed and multi.in_press and (k.mods == multi.mods or k.mods == "") then
        multi.in_press = k.kind ~= "Release"
        return ""
      end
      return nil -- the drag or release of the first press
    end
    if k and k.button == multi.button and k.mods == multi.mods and next_press(multi, k) then
      if key == typed then
        keep_press(multi, k)
        return ""
      end
      multi.taken = k -- a mapping takes it, and runs next
      return nil
    end
    end_multiclick() -- another key, such as a new click
    return nil
  end, multiclick_ns)
end

---Whether the press click() runs for, mapped to `lhs`, is the next press of the click
---keep_multiclick() keeps, which then keeps it: duet maps the double, triple and
---quadruple clicks of a key too, for a CTRL-click right after a plain click.
---@param lhs string
---@return boolean
local function take_multiclick(lhs)
  local k = mouse_key(vim.keycode(lhs))
  local taken = multi and multi.taken
  ---@cast multi -? -- read below only when `taken` is set, so `multi` is
  if
    not (k and taken)
    or k.kind ~= "Mouse"
    or k.button ~= multi.button
    or k.mods ~= multi.mods
    or k.count ~= taken.count
    -- Another duet terminal under the same cell. A file the click opened is current
    -- when the press comes to duet's global mapping (see map_global()).
    or (vim.api.nvim_get_current_buf() ~= multi.buf and require("duet.terminal").session_of(0) ~= nil)
  then
    return false
  end
  keep_press(multi, k)
  return true
end

---The global (not buffer-local) mapping of `lhs` in `mode`, as nvim_get_keymap() has
---it. The terminal's buffer-local one is duet's own.
---@param lhs string raw key codes
---@param mode string
---@return table|nil
local function global_mapping(lhs, mode)
  for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
    if (map.lhsraw or vim.keycode(map.lhs)) == lhs then
      return map
    end
  end
  return nil
end

-- The description of duet's mappings of the click, which tells them from yours.
local DESC = "duet: open the file link clicked"

-- The keys map_global() mapped, by raw key code: the key as given, and your global
-- Normal-mode mapping of it that duet's replaced, if any.
---@type table<string, { lhs: string, user: table|nil }>
local globals = {}

---Your own global mapping of `lhs` in `mode`: the global one, unless it is duet's own
---from map_global(), whose place it took then.
---@param lhs string raw key codes
---@param mode string
---@return table|nil
local function user_mapping(lhs, mode)
  local map = global_mapping(lhs, mode)
  if map and map.desc == DESC then
    local entry = globals[lhs]
    return entry and entry.user or nil
  end
  return map
end

---Map `keys` globally in Normal mode to click(), so a click on a duet terminal's link
---opens it from any window, and stop mapping the keys mapped before that are not in
---`keys`. Your own global Normal-mode mapping of a key is kept for replay() and put back
---when duet stops mapping the key.
---Keys that are not a mouse click, such as `gf`, are left alone: they stay mapped in the
---terminal only. A key you map globally after duet did keeps your mapping.
---@param keys string[] the keys bound to `"open_link_mouse"`, with their counted clicks
function M.map_global(keys)
  local want = {}
  for _, key in ipairs(keys) do
    local code = vim.keycode(key)
    if M.click_keys(key) then
      want[code] = true
      local current = global_mapping(code, "n")
      local entry = globals[code]
      local own = current and current.desc == DESC
      if entry and current and not own then
        entry.user = nil -- you mapped it after duet: yours stays
      elseif not (entry and own) then
        -- Mapped before duet, or by nobody: keep yours, if any, until duet stops mapping it.
        local user = current and not own and current or (entry and entry.user) or nil
        globals[code] = { lhs = key, user = user }
        vim.keymap.set("n", key, function()
          M.click(key)
        end, { desc = DESC })
      end
    end
  end
  for code, entry in pairs(globals) do
    if not want[code] then
      globals[code] = nil
      local current = global_mapping(code, "n")
      -- Left alone when you mapped the key since.
      if current and current.desc == DESC then
        pcall(vim.keymap.del, "n", entry.lhs)
        if entry.user then
          vim.fn.mapset("n", false, entry.user)
        end
      end
    end
  end
end

---The register given before the key in Normal mode, as `"x`, or "" for the default one.
---@return string
local function register_prefix()
  local clipboard = vim.o.clipboard
  local default = clipboard:find("unnamedplus") and "+" or clipboard:find("unnamed") and "*" or '"'
  return vim.v.register ~= default and ('"' .. vim.v.register) or ""
end

local restore_ns = vim.api.nvim_create_namespace("duet.links.restore")
-- The key a mapping with a Lua callback gives (K_SPECIAL, KS_EXTRA, KE_LUA).
local K_LUA = "\128\253g"

-- duet's own mapping that replay() swapped out for yours, until restore() puts it back.
-- `map` is nil when duet's mapping was the global one: the copy of yours, `copy`, is then
-- removed.
---@type { buf: integer, mode: string, lhs: string, map: table|nil, copy?: table }|nil
local swapped

---Put back duet's mapping that replay() swapped out, if it still is.
local function restore()
  local swap = swapped
  if not swap then
    return
  end
  swapped = nil
  vim.on_key(nil, restore_ns)
  if vim.api.nvim_buf_is_valid(swap.buf) then
    if swap.map then
      vim.api.nvim_buf_call(swap.buf, function()
        vim.fn.mapset(swap.mode, false, swap.map)
      end)
    else
      -- Only the copy: a buffer-local mapping set since, such as at LspAttach, stays.
      local now = vim.api.nvim_buf_call(swap.buf, function()
        return vim.fn.maparg(swap.lhs, swap.mode, false, true)
      end)
      local copy = swap.copy or {}
      local same = now.buffer == 1
        and now.sid == copy.sid
        and rawequal(now.callback, copy.callback)
        and now.rhs == copy.rhs
      if same then
        pcall(vim.keymap.del, swap.mode, swap.lhs, { buffer = swap.buf })
      end
    end
  end
end

---Do with a click `lhs` that is not on a duet terminal's text what Neovim does without
---duet's mapping: run your own global mapping of it, else the built-in action, after the
---register and count typed before it. In Terminal mode with no Terminal-mode mapping,
---Neovim leaves Terminal mode and reads the click again in Normal mode, where your
---mapping, or duet's own, gets it.
---
---Your mapping runs as Neovim runs it, in its script and with its flags: for one key,
---duet's buffer-local mapping is swapped for a copy of yours (in another buffer, where
---duet's global one ran, the copy is added and then removed) and the click is fed again.
---duet's comes back with the first key your mapping gives, which |vim.on_key()| sees
---once the mapping has been applied. No key is fed for that: a command of yours still
---waiting for a key, such as `r`, would read it.
---@param lhs string the key the action is mapped to
local function replay(lhs)
  restore()
  local code = vim.keycode(lhs)
  local terminal_mode = vim.api.nvim_get_mode().mode == "t"
  local mode = terminal_mode and "t" or "n"
  local map = user_mapping(code, mode)
  if not map and terminal_mode and user_mapping(code, "n") then
    vim.api.nvim_feedkeys(code, "mi", false)
    vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-N>"), "ni", false)
    return
  end
  -- Fed ahead of the release or drag that may already be waiting: each feed with "i"
  -- goes in front of the one before, so they are fed last key first.
  local prefix = terminal_mode and "" or register_prefix() .. (vim.v.count > 0 and vim.v.count or "")
  if not map then
    vim.api.nvim_feedkeys(prefix .. code, "ni", false)
    return
  end
  -- duet's buffer-local mapping in a terminal, else its global one (see map_global()).
  local own = vim.fn.maparg(lhs, mode, false, true)
  swapped = {
    buf = vim.api.nvim_get_current_buf(),
    mode = mode,
    lhs = lhs,
    map = own.buffer == 1 and own or nil,
  }
  local copy = vim.deepcopy(map)
  -- Used at once: a longer mapping of yours that starts with the click would wait for
  -- more keys, and duet's mapping could be back by then.
  copy.buffer, copy.nowait, copy.mode, copy.mode_bits = 1, 1, mode, nil
  swapped.copy = copy
  vim.fn.mapset(mode, false, copy)
  vim.api.nvim_feedkeys(code, "mi", false)
  if prefix ~= "" then
    vim.api.nvim_feedkeys(prefix, "ni", false)
  end
  local before = #prefix -- keys read before the click: the register and count are ASCII
  vim.on_key(function(key)
    if before > 0 then
      before = before - 1
    elseif key == K_LUA then
      -- Your Lua callback, still to run: removing its copy now would lose it.
      vim.on_key(nil, restore_ns)
    else
      restore()
    end
  end, restore_ns)
  -- A mapping that gives no key, such as <Nop>, or keys an error dropped: once the keys
  -- fed are read.
  vim.schedule(restore)
end

---Make `win` the current window and `prev` the previous one (|CTRL-W_p|), without
---autocommands. An invalid window is skipped.
---@param prev integer|nil
---@param win integer
local function hop(prev, win)
  for _, w in ipairs({ prev or 0, win }) do
    if w ~= 0 and vim.api.nvim_win_is_valid(w) then
      vim.cmd(("noautocmd call win_gotoid(%d)"):format(w))
    end
  end
end

---Open the link under the mouse (the `"open_link_mouse"` key action, mapped to a click
---in Terminal and Normal mode in the terminal, and globally in Normal mode). A click on a
---duet terminal's text that is not a link does nothing. A click anywhere else, such as
---another window or a status line, does what it does without duet: your own global
---mapping of `lhs`, else Neovim's built-in action. The
---rest of a double or triple click on the text is kept, so it does not act there.
---
---duet maps the double, triple and quadruple clicks of the key too (`<2-C-LeftMouse>`,
---…): Neovim counts clicks whatever the modifiers, so a CTRL-click right after a plain
---click is one. Such a press acts as a single click, unless it is the next press of a
---click this already handled.
---@param lhs string the key the action is mapped to, e.g. `"<C-LeftMouse>"`
function M.click(lhs)
  local links = require("duet.links")
  if take_multiclick(lhs) then
    return
  end
  local terminals = require("duet.terminal")
  local link, win = links.at_mouse()
  -- The command-line window can't be left for the terminal (E11): Neovim's own click.
  if not win or (vim.fn.getcmdwintype() ~= "" and terminals.session_of(0) == nil) then
    replay(lhs)
    return
  end
  keep_multiclick(lhs)
  if not link then
    if terminals.session_of(0) ~= nil then
      keep_rest(vim.api.nvim_get_current_buf(), lhs)
    end
    return
  end
  local from, terminal_mode = vim.api.nvim_get_current_win(), vim.api.nvim_get_mode().mode == "t"
  -- From a window that is not a duet terminal (through duet's global mapping), the
  -- terminal is only where the link is read: it is entered and left without autocommands
  -- (no `auto_insert`, no layout change), and the previous window is kept.
  local through = win ~= from and terminals.session_of(vim.api.nvim_win_get_buf(from)) == nil
  local prev = through and vim.fn.win_getid(vim.fn.winnr("#")) or nil
  if through then
    vim.cmd(("noautocmd call win_gotoid(%d)"):format(win))
  elseif win ~= from then
    vim.api.nvim_set_current_win(win)
  end
  local ok, err = links.open(link)
  if through then
    local opened = vim.api.nvim_get_current_win()
    if ok and opened ~= from then
      hop(from, opened) -- CTRL-W p goes back to where the click came from
    else
      hop(prev, from) -- back where the click came from, as it was
    end
  end
  if not ok then
    -- open() restored the clicked window; go back to where the click came from.
    if vim.api.nvim_win_is_valid(from) and vim.api.nvim_get_current_win() ~= from then
      vim.api.nvim_set_current_win(from)
    end
    if terminal_mode and vim.bo.buftype == "terminal" then
      vim.cmd.startinsert()
    end
    if terminals.session_of(0) ~= nil then
      keep_rest(vim.api.nvim_get_current_buf(), lhs)
    end
    require("duet.util").notify(err or "links: nothing to open", vim.log.levels.WARN)
  end
end

-- Health ---------------------------------------------------------------------

---Report on opening links with a mouse click (for |duet-health|): the keys bound to
---the click actions (see duet.terminal.keys), and whether 'mouse' lets the
---click reach Neovim: Terminal and Normal mode get clicks with its `n` flag (or `a`).
function M.health()
  local bound = require("duet.terminal.keys").bound(function(action)
    return action.click == true
  end)
  local keys = vim.tbl_keys(bound)
  if #keys == 0 then
    vim.health.info("no key in terminal.keys opens a link with a mouse click")
    return
  end
  table.sort(keys)
  local names = table.concat(keys, ", ")
  for _, lhs in ipairs(keys) do
    if not M.click_keys(lhs) then
      vim.health.warn(("%s opens the link under the mouse but is not a mouse click"):format(lhs), {
        ("Bind `%s` to a mouse key such as `<C-LeftMouse>`: in Terminal mode this key no longer reaches the agent"):format(
          bound[lhs].name
        ),
      })
    end
  end
  local mouse = vim.o.mouse
  if not mouse:find("[an]") then
    vim.health.warn(
      ("'mouse' is %q, so the terminal gets no mouse clicks and %s cannot open links"):format(mouse, names),
      { "Enable the mouse in Normal mode, e.g. `vim.o.mouse = 'nvi'` (the default) or 'a'" }
    )
  else
    vim.health.ok(("%s opens links ('mouse' is %q)"):format(names, vim.o.mouse))
  end
end

return M
