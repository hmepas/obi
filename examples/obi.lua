-- Opinionated Hammerspoon config for obi-wm.
-- Zero external shell scripts, zero jq. Matches examples/config.toml.
--
-- Setup:
--   1. Copy this file to ~/.hammerspoon/obi.lua
--   2. Add `require("obi")` to ~/.hammerspoon/init.lua
--   3. Reload Hammerspoon (press alt+shift-/ anytime for the live cheatsheet)
--
-- Modifiers:
--   alt        Spaces, focus, layouts
--   alt+shift  Move windows between spaces/displays, warp, zoom
--   hyper      ctrl+alt+shift+cmd (mapped from fn via Karabiner)
--   super      cmd+alt+ctrl       (mapped from CapsLock via Karabiner)
--
-- Karabiner setup for super/hyper:
--   https://github.com/hmepas/dotfiles-base/blob/main/stow/macos-common/.config/karabiner/karabiner.json

local home = os.getenv("HOME") or ""

local function findObiBin()
  local candidates = {
    "/opt/homebrew/opt/obi/obi.app/Contents/MacOS/obi", -- Homebrew (Apple Silicon)
    "/opt/homebrew/bin/obi",
    home .. "/Applications/obi.app/Contents/MacOS/obi", -- built with scripts/deploy.sh
  }
  for _, path in ipairs(candidates) do
    if hs.fs.attributes(path) then return path end
  end
  return candidates[1]
end

local OBI_BIN       = findObiBin()
local OBI_MODE_FILE = home .. "/Library/Caches/obi/mode" -- must match mode_file in config.toml

-- ---------------------------------------------------------------------------
-- obi CLI helpers (async, no shell)
-- ---------------------------------------------------------------------------

local wm = {}

local function cliArgs(list)
  local full = { "-m" }
  for _, a in ipairs(list) do table.insert(full, a) end
  return full
end

-- Always address spaces by label: a bare number is a Mission Control index,
-- which differs from the label when two displays are connected.
function wm.label(name) return "label:" .. name end

function wm.cmd(list)
  hs.task.new(OBI_BIN, nil, cliArgs(list)):start()
end

-- Try commands in order until one exits with code 0 (replaces `||` chains).
function wm.tryCmd(...)
  local chains = { ... }
  local function step(i)
    if i > #chains then return end
    hs.task.new(OBI_BIN, function(code)
      if code ~= 0 then step(i + 1) end
    end, cliArgs(chains[i])):start()
  end
  step(1)
end

-- Run commands strictly in order, ignoring exit codes.
function wm.seq(...)
  local chains = { ... }
  local function step(i)
    if i > #chains then return end
    hs.task.new(OBI_BIN, function() step(i + 1) end, cliArgs(chains[i])):start()
  end
  step(1)
end

-- Run a query and pass the decoded JSON (or nil) to fn.
function wm.query(list, fn)
  hs.task.new(OBI_BIN, function(code, out)
    fn(code == 0 and hs.json.decode(out) or nil)
  end, cliArgs(list)):start()
end

-- Update obi's mode badge (obi watches the file directly).
function wm.setMode(name, color)
  local dir = OBI_MODE_FILE:match("(.*)/")
  if dir then hs.fs.mkdir(dir) end
  local f = io.open(OBI_MODE_FILE, "w")
  if not f then return end
  f:write(hs.json.encode({ mode = name, color = color or "main" }))
  f:close()
end

-- ---------------------------------------------------------------------------
-- Keybind registry (powers service mode disable/enable + alt+? cheatsheet)
-- ---------------------------------------------------------------------------

local kbd = { list = {}, registry = {}, group = "Other" }

local alt       = { "alt" }
local alt_shift = { "alt", "shift" }
local hyper     = { "ctrl", "alt", "shift", "cmd" }
local super     = { "cmd", "alt", "ctrl" }

function kbd.setGroup(name) kbd.group = name end

function kbd.register(mods, key, desc)
  table.insert(kbd.registry, { group = kbd.group, mods = mods, key = key, desc = desc })
end

function kbd.bind(mods, key, a, b)
  local desc, fn = a, b
  if type(a) == "function" then desc, fn = nil, a end
  local hk = hs.hotkey.bind(mods, key, fn)
  table.insert(kbd.list, hk)
  if desc then kbd.register(mods, key, desc) end
  return hk
end

function kbd.disableAll()
  for _, hk in ipairs(kbd.list) do hk:disable() end
end

function kbd.enableAll()
  for _, hk in ipairs(kbd.list) do hk:enable() end
end

-- ---------------------------------------------------------------------------
-- Live cheatsheet (alt+shift-/) and modal which-key popup
-- ---------------------------------------------------------------------------

local cs = {}
do
  local MOD_ORDER = { "ctrl", "alt", "shift", "cmd" }
  local MOD_GLYPH = { ctrl = "⌃", alt = "⌥", shift = "⇧", cmd = "⌘" }
  local KEY_GLYPH = { ["return"] = "⏎", escape = "⎋", space = "␣", tab = "⇥" }
  local COLORS = {
    bg     = { hex = "#16161e", alpha = 0.96 },
    header = { hex = "#e8b35a" },
    key    = { hex = "#7fb4ff" },
    desc   = { hex = "#d8d8e0" },
    dim    = { hex = "#8a8a96" },
    red    = { hex = "#e06c75" },
  }
  cs.accentRed = COLORS.red

  local function modLabel(mods)
    local set, n = {}, 0
    for _, m in ipairs(mods) do set[m] = true; n = n + 1 end
    if n == 4 then return "✦" end
    if n == 3 and set.ctrl and set.alt and set.cmd then return "●" end
    local s = ""
    for _, m in ipairs(MOD_ORDER) do
      if set[m] then s = s .. MOD_GLYPH[m] end
    end
    return s
  end

  local sheet, escKey, modeCanvas

  local function hideSheet()
    if sheet then sheet:delete(); sheet = nil end
    if escKey then escKey:delete(); escKey = nil end
  end

  local function showSheet()
    local byName, groups = {}, {}
    for _, e in ipairs(kbd.registry) do
      local g = byName[e.group]
      if not g then
        g = { name = e.group, entries = {} }
        byName[e.group] = g
        table.insert(groups, g)
      end
      table.insert(g.entries, e)
    end

    local pad, colW, keyW, rowH, hdrH, gap, legH = 24, 360, 108, 21, 32, 10, 28
    local cols, heights = { {}, {} }, { 0, 0 }
    for _, g in ipairs(groups) do
      local ci = heights[1] <= heights[2] and 1 or 2
      table.insert(cols[ci], g)
      heights[ci] = heights[ci] + hdrH + #g.entries * rowH + gap
    end

    local w = pad * 2 + colW * 2
    local h = pad * 2 + math.max(heights[1], heights[2]) + legH
    local sf = hs.screen.mainScreen():frame()
    local c = hs.canvas.new(hs.geometry.rect(sf.x + (sf.w - w) / 2, sf.y + (sf.h - h) / 2, w, h))

    c:appendElements({
      type = "rectangle", action = "fill",
      roundedRectRadii = { xRadius = 14, yRadius = 14 },
      fillColor = COLORS.bg,
    })

    for ci, col in ipairs(cols) do
      local x, y = pad + (ci - 1) * colW, pad
      for _, g in ipairs(col) do
        c:appendElements({
          type = "text", text = g.name:upper(),
          textFont = ".AppleSystemUIFontBold", textSize = 13, textColor = COLORS.header,
          frame = { x = x, y = y + 6, w = colW - 16, h = hdrH - 6 },
        })
        y = y + hdrH
        for _, e in ipairs(g.entries) do
          c:appendElements({
            type = "text", text = modLabel(e.mods) .. " " .. (KEY_GLYPH[e.key] or e.key),
            textFont = "Menlo", textSize = 12, textColor = COLORS.key,
            frame = { x = x, y = y, w = keyW, h = rowH },
          }, {
            type = "text", text = e.desc,
            textFont = ".AppleSystemUIFont", textSize = 12, textColor = COLORS.desc,
            frame = { x = x + keyW + 8, y = y, w = colW - keyW - 24, h = rowH },
          })
          y = y + rowH
        end
        y = y + gap
      end
    end

    c:appendElements({
      type = "text",
      text = "✦ hyper (⌃⌥⇧⌘)   ● super (⌘⌥⌃)   ⎋ / click / ⌥⇧/ to close",
      textFont = ".AppleSystemUIFont", textSize = 11,
      textColor = COLORS.dim, textAlignment = "center",
      frame = { x = 0, y = h - legH, w = w, h = rowH },
    })

    c:level(hs.canvas.windowLevels.overlay)
    c:behaviorAsLabels({ "canJoinAllSpaces" })
    c:canvasMouseEvents(true, false, false, false)
    c:mouseCallback(hideSheet)
    c:show(0.12)
    sheet = c
    escKey = hs.hotkey.bind({}, "escape", hideSheet)
  end

  function cs.toggle()
    if sheet then hideSheet() else showSheet() end
  end

  function cs.hideMode()
    if modeCanvas then modeCanvas:delete(); modeCanvas = nil end
  end

  function cs.showMode(title, entries, accent)
    cs.hideMode()
    local pad, rowH, hdrH = 22, 21, 30
    local w = 310
    local h = 16 + hdrH + #entries * rowH + 16
    local sf = hs.screen.mainScreen():frame()
    local c = hs.canvas.new(hs.geometry.rect(sf.x + (sf.w - w) / 2, sf.y + sf.h * 0.60, w, h))

    c:appendElements({
      type = "rectangle", action = "fill",
      roundedRectRadii = { xRadius = 12, yRadius = 12 },
      fillColor = COLORS.bg,
    }, {
      type = "text", text = title,
      textFont = ".AppleSystemUIFontBold", textSize = 13, textColor = accent or COLORS.header,
      frame = { x = pad, y = 16, w = w - pad * 2, h = hdrH - 8 },
    })

    local y = 16 + hdrH
    for _, e in ipairs(entries) do
      c:appendElements({
        type = "text", text = e.key,
        textFont = "Menlo", textSize = 12, textColor = COLORS.key,
        frame = { x = pad, y = y, w = 56, h = rowH },
      }, {
        type = "text", text = e.desc,
        textFont = ".AppleSystemUIFont", textSize = 12, textColor = COLORS.desc,
        frame = { x = pad + 64, y = y, w = w - pad * 2 - 64, h = rowH },
      })
      y = y + rowH
    end

    c:level(hs.canvas.windowLevels.overlay)
    c:behaviorAsLabels({ "canJoinAllSpaces" })
    c:show(0.1)
    modeCanvas = c
  end
end

-- ---------------------------------------------------------------------------
-- Spaces (1..9 session spaces, C/M/V/T/G/B mnemonic spaces, 16 parked apps)
-- ---------------------------------------------------------------------------

kbd.setGroup("Spaces")

kbd.register(alt, "1..9", "Focus session space 1-9")
for i = 1, 9 do
  kbd.bind(alt, tostring(i), function()
    wm.cmd({ "space", "--focus", wm.label(tostring(i)) })
  end)
end

kbd.register(alt, "c m v t b", "Focus mnemonic space")
for k, label in pairs({ c = "C", m = "M", v = "V", t = "T", b = "B" }) do
  kbd.bind(alt, k, function()
    wm.cmd({ "space", "--focus", wm.label(label) })
  end)
end

kbd.bind(alt, "tab", "Focus recent space", function()
  wm.cmd({ "space", "--focus", "recent" })
end)
kbd.bind(alt, "`", "Focus recent display", function()
  wm.cmd({ "display", "--focus", "recent" })
end)

kbd.register(alt_shift, "1..9", "Move window to space 1-9")
for i = 1, 9 do
  kbd.bind(alt_shift, tostring(i), function()
    wm.cmd({ "window", "--space", wm.label(tostring(i)) })
  end)
end

kbd.register(alt_shift, "c m v t g b", "Move window to mnemonic space")
for k, label in pairs({ c = "C", m = "M", v = "V", t = "T", g = "G", b = "B" }) do
  kbd.bind(alt_shift, k, function()
    wm.cmd({ "window", "--space", wm.label(label) })
  end)
end

kbd.bind(alt_shift, "o", "Park window on space 16", function()
  wm.cmd({ "window", "--space", wm.label("16") })
end)

-- ---------------------------------------------------------------------------
-- Apps (mnemonic app shortcuts; single-window apps live on parked space 16)
-- ---------------------------------------------------------------------------

kbd.setGroup("Apps")

kbd.bind(alt, "o", "Obsidian", function() hs.application.launchOrFocus("Obsidian") end)
kbd.bind(alt, "s", "Safari",   function() hs.application.launchOrFocus("Safari") end)

-- Bitwarden: launchOrFocus triggers a reopen event that re-applies stale saved
-- bounds and makes the window jump displays while tiled. Focus via obi instead
-- when a window already exists.
kbd.bind(alt, "w", "Bitwarden", function()
  local app = hs.application.applicationsForBundleID("com.bitwarden.desktop")[1]
  local win = app and app:mainWindow()
  if not win then
    hs.application.launchOrFocus("Bitwarden")
    return
  end
  wm.cmd({ "window", "--focus", tostring(win:id()) })
end)

-- Telegram + space G: Telegram's main window can reopen without a window_created
-- event and drift off G. Pull the main window (lowest-id AXStandardWindow, skipping
-- the invisible Media viewer and keeping pop-out chats in place) back to G and focus it.
kbd.bind(alt, "g", "Telegram -> space G", function()
  wm.query({ "query", "--windows" }, function(wins)
    local main
    for _, w in ipairs(wins or {}) do
      if w.app == "Telegram" and w.subrole == "AXStandardWindow" and (not main or w.id < main.id) then
        main = w
      end
    end
    if not main then
      hs.application.launchOrFocus("Telegram")
      wm.cmd({ "space", "--focus", wm.label("G") })
      return
    end
    local id = tostring(main.id)
    wm.seq(
      { "window", id, "--space", wm.label("G") },
      { "space", "--focus", wm.label("G") },
      { "window", "--focus", id }
    )
  end)
end)

-- Finder: focus an existing Finder window on the current space, or pull/create one here.
kbd.bind(alt, "f", "Finder on current space", function()
  wm.query({ "query", "--spaces", "--space" }, function(cur)
    if not cur then return end
    local targetSpace = (cur.label and cur.label ~= "") and wm.label(cur.label) or tostring(cur.index)
    wm.query({ "query", "--windows" }, function(wins)
      local onSpace, anywhere
      for _, w in ipairs(wins or {}) do
        if w.app == "Finder" then
          if w.space == cur.index and (not onSpace or w.id > onSpace.id) then onSpace = w end
          if not anywhere or w.id > anywhere.id then anywhere = w end
        end
      end
      if onSpace then
        wm.cmd({ "window", "--focus", tostring(onSpace.id) })
      elseif anywhere then
        wm.cmd({ "window", tostring(anywhere.id), "--space", targetSpace, "--focus" })
      else
        hs.osascript.applescript('tell application "Finder" to make new Finder window to (path to home folder)')
        hs.timer.doAfter(0.1, function() hs.application.launchOrFocus("Finder") end)
      end
    end)
  end)
end)

-- ---------------------------------------------------------------------------
-- Windows (focus, warp, swap, native cycle & smart resize, layouts, float)
-- ---------------------------------------------------------------------------

local function centerFocusedWindow(resize4x3)
  local fw = hs.window.focusedWindow()
  if not fw then return end
  local sf = (fw:screen() or hs.screen.mainScreen()):frame()
  local frame
  if resize4x3 then
    local w = math.min(math.max(1000, sf.w * 0.40), sf.w * 0.85)
    local h = w * 0.75
    if h > sf.h * 0.85 then h = sf.h * 0.85; w = h * 4 / 3 end
    frame = hs.geometry.rect(sf.x + (sf.w - w) / 2, sf.y + (sf.h - h) / 2, w, h)
  else
    frame = fw:frame()
    frame.x = sf.x + (sf.w - frame.w) / 2
    frame.y = sf.y + (sf.h - frame.h) / 2
  end
  fw:setFrame(frame, 0)
end

local function floatAndCenter()
  wm.query({ "query", "--windows", "--window" }, function(win)
    if win and win["is-floating"] then
      centerFocusedWindow(true)
    else
      wm.cmd({ "window", "--toggle", "float" })
      hs.timer.doAfter(0.08, function() centerFocusedWindow(true) end)
    end
  end)
end

kbd.setGroup("Windows")

-- Directional focus (k/j fall back across stacked displays, then recent window)
kbd.register(alt, "h j k l", "Focus window (north/south -> display)")
kbd.bind(alt, "h", function() wm.cmd({ "window", "--focus", "west" }) end)
kbd.bind(alt, "l", function() wm.cmd({ "window", "--focus", "east" }) end)
kbd.bind(alt, "k", function()
  wm.tryCmd(
    { "window", "--focus", "north" },
    { "display", "--focus", "north" },
    { "window", "--focus", "recent" }
  )
end)
kbd.bind(alt, "j", function()
  wm.tryCmd(
    { "window", "--focus", "south" },
    { "display", "--focus", "south" },
    { "window", "--focus", "recent" }
  )
end)

-- Native obi cycle across every window on the focused space (tiled + floating, wrapping)
kbd.register(alt, "n / p", "Cycle space windows")
kbd.bind(alt, "n", function() wm.cmd({ "window", "--focus", "next" }) end)
kbd.bind(alt, "p", function() wm.cmd({ "window", "--focus", "prev" }) end)

-- Warp into split
kbd.register(alt_shift, "h j k l", "Warp window into split")
kbd.bind(alt_shift, "h", function() wm.cmd({ "window", "--warp", "west" }) end)
kbd.bind(alt_shift, "l", function() wm.cmd({ "window", "--warp", "east" }) end)
kbd.bind(alt_shift, "k", function() wm.cmd({ "window", "--warp", "north" }) end)
kbd.bind(alt_shift, "j", function() wm.cmd({ "window", "--warp", "south" }) end)

-- Swap in bsp, or nudge if floating
kbd.register(hyper, "h j k l", "Swap window (nudge if floating)")
kbd.bind(hyper, "h", function() wm.tryCmd({ "window", "--swap", "west" },  { "window", "--move", "rel:-100:0" }) end)
kbd.bind(hyper, "l", function() wm.tryCmd({ "window", "--swap", "east" },  { "window", "--move", "rel:100:0" }) end)
kbd.bind(hyper, "k", function() wm.tryCmd({ "window", "--swap", "north" }, { "window", "--move", "rel:0:-100" }) end)
kbd.bind(hyper, "j", function() wm.tryCmd({ "window", "--swap", "south" }, { "window", "--move", "rel:0:100" }) end)

-- Native obi smart resize (along window's split, or both axes when floating)
kbd.register(hyper, "= / -", "Resize grow / shrink")
kbd.bind(hyper, "=", function() wm.cmd({ "window", "--resize", "grow:50" }) end)
kbd.bind(hyper, "-", function() wm.cmd({ "window", "--resize", "shrink:50" }) end)

kbd.register(super, "= / -", "Resize perpendicular split (uncle)")
kbd.bind(super, "=", function() wm.cmd({ "window", "uncle", "--resize", "shrink:50" }) end)
kbd.bind(super, "-", function() wm.cmd({ "window", "uncle", "--resize", "grow:50" }) end)

-- Displays
kbd.bind(alt_shift, "w", "Move window to display 2", function() wm.cmd({ "window", "--display", "2", "--focus" }) end)
kbd.bind(alt_shift, "s", "Move window to display 1", function() wm.cmd({ "window", "--display", "1", "--focus" }) end)

-- Layouts (alt-, rotates bsp, or switches into bsp if currently stacked/floating)
kbd.bind(alt, ",",     "Rotate bsp / switch to bsp", function()
  wm.tryCmd({ "space", "--rotate", "90" }, { "space", "--layout", "bsp" })
end)
kbd.bind(alt, "/",     "Stack layout", function() wm.cmd({ "space", "--layout", "stack" }) end)
kbd.bind(alt, "space", "Float layout", function() wm.cmd({ "space", "--layout", "float" }) end)

-- Float, split, fullscreen, close
kbd.bind(hyper,     "f",      "Toggle float",           function() wm.cmd({ "window", "--toggle", "float" }) end)
kbd.bind(super,     "s",      "Toggle split axis",      function() wm.cmd({ "window", "--toggle", "split" }) end)
kbd.bind(super,     "c",      "Float + center (4:3)",   floatAndCenter)
kbd.bind(hyper,     "space",  "Center window",          function() centerFocusedWindow(false) end)
kbd.bind(alt_shift, "f",      "Zoom fullscreen",        function() wm.cmd({ "window", "--toggle", "zoom-fullscreen" }) end)
kbd.bind(hyper,     "return", "Native fullscreen",      function() wm.cmd({ "window", "--toggle", "native-fullscreen" }) end)
kbd.bind(hyper,     "c",      "Close window",           function() wm.cmd({ "window", "--close" }) end)

-- ---------------------------------------------------------------------------
-- Modes (wired to obi's mode_file badge + which-key popup)
-- ---------------------------------------------------------------------------

kbd.setGroup("Modes")

-- App-launch mode (alt-a -> single key -> exits automatically)
do
  local m = hs.hotkey.modal.new()
  local entries = {}

  local function enter()
    wm.setMode("app_launch", "red")
    cs.showMode("APP LAUNCH", entries)
    m:enter()
  end

  local function exit()
    m:exit()
    wm.setMode("", "main")
    cs.hideMode()
  end

  local function entry(key, desc, fn)
    table.insert(entries, { key = key, desc = desc })
    m:bind({}, key, function() fn(); exit() end)
  end

  entry("w", "WhatsApp",             function() hs.application.launchOrFocus("WhatsApp") end)
  entry("c", "Calendar",             function() hs.application.launchOrFocus("Calendar") end)
  entry("o", "OBS Studio",           function() hs.application.launchOrFocus("OBS") end)
  entry("s", "Safari (new window)",  function()
    hs.osascript.applescript('tell application "Safari" to make new document')
  end)
  entry("t", "Ghostty (new window)", function()
    hs.osascript.applescript([[
      if application "Ghostty" is running then
        tell application "Ghostty" to new window
      else
        tell application "Ghostty" to activate
      end if
    ]])
  end)
  -- Open a Zoom link from the clipboard directly on space V
  entry("v", "Zoom link from clipboard", function()
    local url = (hs.pasteboard.getContents() or ""):match("^%s*(.-)%s*$")
    local host, id = url:match("^https://([%w%.%-]*zoom%.us)/j/(%d+)")
    if not host then
      hs.alert.show("Clipboard does not contain a Zoom link")
      return
    end
    local pwd = url:match("[?&]pwd=([^&#]*)") or ""
    wm.cmd({ "space", "--focus", wm.label("V") })
    hs.timer.doAfter(0.3, function()
      hs.urlevent.openURL(string.format("zoommtg://%s/join?confno=%s&pwd=%s", host, id, pwd))
    end)
  end)

  table.insert(entries, { key = "⎋ ⏎", desc = "cancel" })
  m:bind({}, "escape", exit)
  m:bind({}, "return", exit)

  kbd.bind(alt, "a", "App launch mode", enter)
end

-- Service mode (hyper-; disables every obi hotkey until esc/return)
do
  local m = hs.hotkey.modal.new()
  local entries = { { key = "⎋ ⏎", desc = "exit, re-enable keys" } }

  local function enter()
    kbd.disableAll()
    wm.setMode("service_mode", "red")
    cs.showMode("SERVICE MODE: keys off", entries, cs.accentRed)
    m:enter()
  end

  local function exit()
    m:exit()
    kbd.enableAll()
    wm.setMode("", "main")
    cs.hideMode()
  end

  -- Bound directly via hs.hotkey.bind so disableAll() cannot trap us.
  kbd.register(hyper, ";", "Service mode (keys off)")
  hs.hotkey.bind(hyper, ";", enter)
  m:bind({}, "escape", exit)
  m:bind({}, "return", exit)
end

-- Cheatsheet: alt+shift-/ (alt+?). Avoid hyper-/: macOS reserves ctrl+alt+shift+cmd+/ for sysdiagnose.
kbd.bind(alt_shift, "/", "Toggle cheatsheet", cs.toggle)
