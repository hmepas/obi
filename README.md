# obi

https://github.com/user-attachments/assets/75e5ee12-374e-4a29-9d7b-997112b790e9

**A small tiling window manager and status bar for macOS, in one Swift binary, without
yabai and without the scripting addition.**

obi started as a native replacement for simple-bar on top of yabai. Then yabai broke on yet
another macOS update, and the bar grew into a window manager of its own. Bar, tiling, space
switching, rules and the active window border now run in one process, SIP stays on, and
yabai-style Hammerspoon bindings keep working.

> Status: personal tool, works on macOS 27.2. It covers the parts of yabai I use and nothing
> else. Expect rough edges.

## What it does

- **Layouts.** `stack` (default), `bsp` (split tree, warp, swap, rotate, split toggle, resize by
  edge, zoom), `float`. Per-space layout, gaps and padding.
- **Space switching without SIP changes.** A synthetic dock swipe with the macOS 27 IOHID
  payload (field 4205), instant, no animation. Rapid requests are queued, not dropped.
- **Spaces by label.** Persistent labels and layouts (they survive restarts), target layouts for
  one and two displays, automatic top-up and rebalancing through Mission Control when a
  display is plugged or unplugged.
- **Rules.** App and title regexes, `manage=off`, `space=` with or without follow, one-shot rules,
  `rule --apply`.
- **yabai-compatible CLI.** `yabai -m space|window|display|query|rule|config ...` through a
  `yabai` symlink to the obi binary, so Hammerspoon and scripts keep working. Same JSON fields,
  same exit codes on failure (the `||` fallback chains rely on them).
- **Active window border.** A SkyLight overlay border around the focused window, hidden in
  Mission Control and fullscreen.
- **Status bar.** Spaces with app icons, the focused space's windows, and data widgets that only
  show up when something is worth looking at (cpu, memory, network, zoom, volume, wifi,
  keyboard layout, date, time). Three themes: `pills`, `band`, `segmented`.

Left out because they need the scripting addition: scratchpads, sticky windows, shadows,
opacity, sub-layers, animations, creating/destroying/moving spaces through yabai commands
(spaces are added and removed through the Mission Control UI instead). No mouse-modifier
move/resize.

## How it works

The window manager keeps its own model of displays, spaces and windows and updates it one event
at a time, the way yabai does: AXObserver per application, NSWorkspace, WindowServer
notifications. Only start, wake and display changes enumerate all windows. The model lives on
one dedicated thread with its own run loop; the bar on the main thread never waits for an AX
call, and AX calls time out after one second, so a hung app cannot freeze the desktop.

Every change goes through one pipeline: decide which windows should be tiled where, reconcile
the layout trees with that, then apply frames for spaces that are visible. Hidden spaces are
laid out when they are shown. Windows on hidden spaces get AX handles through
`_AXUIElementCreateWithRemoteToken`, so they can be managed without visiting them first. Space
focus is an explicit state machine: the swipe is asynchronous, state follows the system's
space-changed event, and a lost swipe times out.

obi resolves private APIs with `dlsym` at runtime. A missing symbol turns one feature off
instead of crashing the app, and `obi wm selftest` lists what went missing after a macOS update.

## Requirements

- macOS 14+ for the bar; the window manager is developed on macOS 27 (Apple Silicon).
- Accessibility permission for `obi.app`.
- System Settings → Desktop & Dock → "Displays have separate Spaces" on.
- [Auto-hide the macOS menu bar](#macos-menu-bar) so obi can use the top of the screen.

### macOS menu bar

Open System Settings → Menu Bar (Control Center on macOS 14 and 15), or open it from Terminal:

```sh
open 'x-apple.systempreferences:com.apple.ControlCenter-Settings.extension?autohide-menubar'
```

Set **Automatically hide and show the menu bar** to **Always**. Move the pointer to the
top edge of the screen to reveal the macOS menu bar.

I use two shortcuts in [my Hammerspoon config](https://github.com/hmepas/dotfiles-base/blob/main/stow/hammerspoon/.hammerspoon/modules/system.lua):

- `Alt-I` reveals the bar, opens the first menu and returns the pointer to its original position.
- `Shift-Alt-I` turns auto-hide off so the bar stays visible. Press it again to restore auto-hide.

Here's a standalone version for `~/.hammerspoon/init.lua`. Reload Hammerspoon after saving.

```lua
hs.hotkey.bind({ "alt" }, "i", function()
  local pos = hs.mouse.absolutePosition()
  local frame = hs.screen.mainScreen():fullFrame()
  local function move(point)
    hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, point):post()
  end
  move({ x = frame.x + 200, y = frame.y })
  hs.timer.doAfter(0.3, function()
    hs.osascript.applescript([[
      tell application "System Events" to tell (process 1 where frontmost is true)
        click menu bar item 1 of menu bar 1
      end tell
    ]])
    move(pos)
  end)
end)

hs.hotkey.bind({ "shift", "alt" }, "i", function()
  hs.osascript.applescript([[
    tell application "System Events"
      tell dock preferences to set autohide menu bar to not autohide menu bar
    end tell
  ]])
end)
```

## Install

Homebrew (Apple Silicon). The formula installs a prebuilt `obi.app` signed with a fixed
certificate, so the Accessibility and Location grants survive upgrades.

```sh
brew tap hmepas/formulae
brew trust --tap hmepas/formulae                      # Homebrew ignores untrusted third-party taps
brew install obi
mkdir -p ~/.config/obi                                # optional: without a config obi uses defaults
curl -fsSL https://raw.githubusercontent.com/hmepas/obi/main/examples/config.toml \
  -o ~/.config/obi/config.toml                        # edit to taste
yabai --stop-service; pkill -x borders                # if you come from yabai
brew services start obi
```

On first start obi asks for Accessibility and waits until it is granted. The wifi widget needs
Location access to show the network name (macOS 27.2+).

obi does not install a `yabai` command. If your hotkeys and scripts call `yabai`, point it at
obi yourself: invoked as `yabai`, the obi binary is a yabai-compatible CLI.

```sh
mv /opt/homebrew/bin/yabai /opt/homebrew/bin/yabai.real      # keep the real one, if any
ln -s /opt/homebrew/opt/obi/obi.app/Contents/MacOS/obi /opt/homebrew/bin/yabai
```

Roll back: `brew services stop obi && brew uninstall obi`; restore `yabai.real` if you moved it.

### From source

```sh
git clone https://github.com/hmepas/obi.git && cd obi
swift build -c release
scripts/bundle.sh .build/release/obi ~/Applications/obi.app
~/Applications/obi.app/Contents/MacOS/obi install      # launchd agent com.hmepas.obi
```

Not next to the Homebrew service: two agents mean two obi instances. `obi uninstall` removes
the agent again.

`bundle.sh` signs with an identity named "obi Code Signing" if your keychain has one, else
the first valid code-signing identity, else ad hoc. With a real certificate the designated
requirement is "bundle id + certificate", so Accessibility and Location grants survive
rebuilds; ad hoc signatures change with every build and macOS asks again. A self-signed
certificate is enough (Keychain Access → Certificate Assistant → Create a Certificate, type
"Code Signing"); it does not need to be trusted. `OBI_SIGN_IDENTITY` overrides the choice.

Releases: `scripts/package.sh X.Y.Z` builds and signs `obi.app` and zips it for the GitHub
release the formula downloads. Homebrew's build sandbox cannot read the login keychain, so the
formula does not build from source. `scripts/release.sh [X.Y.Z] [NOTES]` ships a change to the
Homebrew install in one go and can be rerun with the same version after a failure. Without a
version it takes the next patch (or resumes the version an unfinished run bumped). It runs:

```sh
swift test
# bump the version in Sources/obi/main.swift, commit "obi X.Y.Z"
git tag vX.Y.Z && git push origin main vX.Y.Z
scripts/package.sh X.Y.Z                              # prints the zip path and its sha256
gh release create vX.Y.Z .build/dist/obi-X.Y.Z-arm64.zip --title vX.Y.Z --notes "..."   # or --generate-notes
# in hmepas/homebrew-formulae: scripts/update-formula.sh obi X.Y.Z, commit "obi X.Y.Z", push
brew update && brew upgrade obi && scripts/dev-run.sh stop && brew services restart obi
```

## Trying it next to yabai

A dev instance has its own bundle (`~/Applications/obi-dev.app`, own Accessibility grant),
socket, state file, config and log, and does not touch the installed obi or the yabai binary:

```sh
scripts/dev-run.sh start     # build and run; config ~/.config/obi/obi-wm-dev.toml (created from the example)
scripts/dev-run.sh log       # follow ~/Library/Logs/obi-dev.log
scripts/dev-run.sh stop
scripts/dev-run.sh swap      # build and run in place of the installed obi: its config, socket, hotkeys
scripts/dev-run.sh prod      # stop the dev build, start the installed obi again
```

Two tiling window managers fight over the same windows, so stop yabai while the dev instance
runs (`yabai --stop-service`, back with `yabai --start-service`). If an older obi (the bar for
yabai) runs from Homebrew, `brew services stop obi` avoids two bars on top of each other.

`scripts/dev-bin/yabai` is a yabai-compatible CLI for the dev instance. To drive it from
Hammerspoon, point `YABAI_BIN` at that file and put `scripts/dev-bin` first in the `PATH` your
helper scripts get; switch back by restoring `/opt/homebrew/bin/yabai`.

## Configuration

`~/.config/obi/config.toml`; reload without restarting via `obi reload` or `kill -HUP`.

For a full opinionated setup covering the space model (numbered session spaces, hidden mnemonic
spaces, parked single-window apps) together with matching single-file configs for Hammerspoon
([examples/obi.lua](examples/obi.lua)) and `skhd` / `skhd.zig` ([examples/skhdrc](examples/skhdrc)),
see [examples/README.md](examples/README.md) and [examples/config.toml](examples/config.toml).

```toml
theme = "pills"                     # pills | band | segmented
mode_file = "~/Library/Caches/obi/mode"

[wm]
default_layout = "stack"            # stack | bsp | float
window_placement = "second_child"
window_insertion_point = "focused"  # focused | first | last
window_origin_display = "focused"   # new windows open on the focused space
mouse_follows_focus = true
focus_cycle_exclude = ["Wispr Flow"]  # apps `window --focus next|prev` skips
window_gap = 8
top_padding = 2
bottom_padding = 4
left_padding = 4
right_padding = 4
# socket_path = "/tmp/obi-wm_$USER.socket"
# state_path = "~/Library/Application Support/obi/state.json"

[wm.spaces]
rebalance_on_start = true           # labels and space count from the lists below
rebalance_on_display_change = true
manage_space_count = true           # add/remove spaces through Mission Control
apply_rules_on_start = true
single = ["1", "2", "3", "C", "M", "T"]
dual_primary = ["1", "2", "C", "M"]
dual_secondary = ["3", "T"]

[wm.spaces.layouts]
3 = "float"

[[wm.rules]]
app = "^Finder$"
manage = false

[[wm.rules]]
app = "^Telegram$"
space = "^G"                        # a label; ^ = follow the window to its space

[borders]
enabled = true
active_color = "0xffe1e3e4"
width = 5.0
blacklist = ["Raycast"]

[spaces]                            # bar: which spaces to show
exclude = ["16"]
show_excluded_when_focused = false  # true: label pill after the layout badge on an excluded space
float_shadow = true                 # floating windows after the layout badge: no pill, a drop shadow
apps_exclude = ["Wispr Flow"]

[widgets.cpu]
threshold = 50

[karabiner]                         # Karabiner-Elements send_user_command, see below
enabled = false
# socket_path = "/tmp/obi-karabiner_$USER.socket"
```

The mode badge reads `{"mode": "app_launch", "color": "red"}` from `mode_file`; Hammerspoon or
skhd write it, obi watches the file.

## CLI

```
obi [--offset PX] [--config PATH]      run the bar + window manager (what launchd starts)
obi -m <domain> <args...>              yabai-style command; same as `yabai -m ...` through a yabai symlink
obi reload | obi theme <name>          reload config / switch theme in the running instance
obi wm rebalance [--apply-rules]       apply the space layout from the config now
obi wm rearrange                       apply all rules to open windows
obi wm selftest [--live-swipe]         check private APIs and permissions
obi wm e2e [--spaces]                  live end-to-end check against the running obi
obi install | uninstall                manage the launchd agent
```

Everything goes over a Unix socket (`/tmp/obi-wm_$USER.socket`); obi listens on no TCP port.

### Karabiner-Elements

With `[karabiner] enabled = true` obi also takes commands from Karabiner-Elements 16+
[`send_user_command`](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/to/send-user-command/),
without starting a process per key press. The payload is the `obi -m` arguments as a JSON array,
`endpoint` is obi's socket (a literal path, Karabiner does not expand `$USER` or `~`):

```json
{
  "type": "basic",
  "from": { "key_code": "c", "modifiers": { "mandatory": ["left_option"] } },
  "to": [{ "send_user_command": {
    "endpoint": "/tmp/obi-karabiner_<your user>.socket",
    "payload": ["space", "--focus", "label:C"]
  } }]
}
```

obi listens on its own socket, not on Karabiner's default `user_command_receiver.sock`, which
stays free for other receivers; `socket_path` in `[karabiner]` moves it. If another receiver
already listens on the path, obi logs an error and leaves it alone. Karabiner
gets no reply: failed commands and malformed payloads go to the log. `obi reload` applies
changes to `[karabiner]`, binds the socket again if its file was removed, and exits with an
error if obi cannot listen.

Supported `yabai -m` subset: `space --focus|--label|--layout|--rotate`, `display --focus`,
`window --focus|--warp|--swap|--move|--resize|--space|--display|--toggle float|split|zoom-fullscreen|native-fullscreen|--close`
(several in one command), `query --spaces|--windows|--displays` with `--space|--window|--display`
filters, `rule --add|--apply|--remove|--list`, `config <key> [value]`. Selectors: labels,
indices, `recent`, `prev`, `next`, `first`, `last`, `mouse`, directions, `stack.*`, window ids,
`uncle`. As in yabai a bare number is an index; `label:<name>` always means a label, so spaces
can be labelled `1`..`9` and still be addressed by label (`space --focus label:5`). Rule
`space=` values are always labels.

Beyond yabai: `window --focus next|prev` cycles every window on the focused space, tiled and
floating, in id order and wraps around (yabai stops at the ends). `window --resize grow:<step>`
and `shrink:<step>` resize along the window's own split whichever side it is on; a floating
window changes `2 * step` in width and height and stops shrinking at 200x120.
`window uncle --resize shrink:<step>` moves the perpendicular split.

Four commands do in one call what a hotkey used to do with a chain of calls and exit codes:

- `window --focus-or-display <dir>` focuses the window in that direction. With no window there
  it focuses the display that lies entirely on that side, so with one display above the other
  only `north` and `south` cross.
- `window --move <dir>[:<step>]` swaps a bsp-tiled window with its neighbour and shifts a
  floating one by `step` points (100 by default). At the edge of the tree and in a stack it
  fails and the window stays put.
- `space --rotate-or-bsp <deg>` rotates a bsp space and switches any other layout to bsp.
- `window --toggle float-center` floats the window at 4:3 in the centre of its display (40% of
  the width, at least 1000 pt, at most 85% of either side). On a floating window it tiles it back.

## Testing

```sh
swift test                                          # simulation, scenarios, socket contract
OBI_SIM_SEEDS=500 swift test --filter SimulationTests   # longer random soak
scripts/dev-run.sh selftest                         # private APIs on this Mac
scripts/dev-run.sh e2e --spaces                     # live, on an empty space
```

The unit tests run the controller against a simulated macOS that reproduces the asynchronous
parts that matter (late swipes, AX echo events, apps launching with windows, focus before
creation, terminals snapping to a grid) and check invariants after every step. Details and the
manual checklist: [docs/testing.md](docs/testing.md).

## Layout of the code

| Path | What |
|---|---|
| `Sources/ObiWMCore` | Platform-free core: model, layouts (`BSPTree.swift`), rules, rebalancer, command dispatcher, socket, TOML config |
| `Sources/ObiBorders` | Focus border engine: layout geometry, CoreGraphics renderer, compositor protocol, border controller |
| `Sources/obi/WM` | macOS adapters: SkyLight bridge, SkyLight border compositor, AX backend, event monitor, WM thread, space-switch gesture, selftest, e2e |
| `Sources/obi/Widgets`, `Themes`, `UI`, `App` | The bar |
| `Tests/ObiWMCoreTests` | Simulated macOS (`FakeWorld.swift`), scenarios, random sessions, socket contract |
| `Tests/ObiBordersTests` | Border geometry, pixel-level rendering checks, compositor call-sequence tests |

## Credits

- [yabai](https://github.com/asmvik/yabai) (MIT): the reference for nearly every macOS detail,
  including focus without SA and AX handles for windows on other spaces (credit there to
  decodism and alt-tab-macos).
- [InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher) (MIT) and the
  Christian-SC26 yabai fork: the macOS 27 dock swipe payload.
- [Hammerspoon](https://www.hammerspoon.org) `hs.spaces`: adding and removing spaces through
  Mission Control.
- Bar layout, palette and glyphs from [simple-bar](https://github.com/Jean-Tinland/simple-bar)
  by Jean Tinland (MIT); [SketchyBar](https://github.com/FelixKratz/SketchyBar) for talking to
  macOS.
