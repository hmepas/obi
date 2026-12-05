# Opinionated obi setup

`obi` does not ship a built-in hotkey daemon. Bring whichever keyboard layer you already use and point it at `obi -m`.

This folder holds one complete, opinionated setup:

- [config.toml](config.toml) for `~/.config/obi/config.toml`
- [obi.lua](obi.lua) for Hammerspoon, one file, no external shell scripts, no `jq`
- [skhdrc](skhdrc) for `skhd` or `skhd.zig`, no external shell scripts, no `jq`

## The space model

Every space has a persistent label, and every hotkey addresses spaces by `label:<name>` rather than Mission Control index. The 16 spaces split into three tiers.

**Session spaces, `1`..`8`, plus `9` as float.** These are the spaces visible in the status bar. Use them for custom multi-window layouts tied to whatever task you are working on right now. Space `9` defaults to `float` for background and utility apps like Spotify or OBS.

**Mnemonic home spaces, `C`, `M`, `V`, `T`, `G`, `B`.** Each one belongs to a fixed app or context: Code, Mail, Video calls, Terminal, Telegram and messengers, Browser. Because you already know what lives on `G` or `M`, there is no reason to spend bar width listing them all the time. `[spaces] exclude` keeps them out of the bar strip, and `show_excluded_when_focused = true` shows a single label pill next to the layout badge whenever you are standing on one.

**Single-window app parking, `16`.** Some apps only ever have one window and work better with an app shortcut than a space shortcut. Here `alt-<key>` is an app mnemonic rather than a space mnemonic: `alt-o` opens or focuses Obsidian, `alt-w` focuses Bitwarden. Their rules place them on space `16`, which is also excluded from the bar, so those windows never clutter a numbered session space. `alt+shift-o` parks a window back on `16`.

With one display, all 16 spaces sit in order. Plug in a second monitor and `obi` puts `5`..`9` on the secondary display while keeping `1`..`4` and the mnemonic spaces on the primary display. Set `manage_space_count = false` in `config.toml` if you do not want `obi` opening Mission Control on startup to create or trim spaces to match those lists.

## Layouts

Spaces default to `stack`, so every window gets the full screen without split micromanagement. Cycle through every window on the focused space, tiled and floating alike, with `alt-n` and `alt-p`. When you actually want side-by-side windows, `alt-,` switches the space to `bsp` and rotates it 90 degrees on subsequent presses. `alt-/` returns to `stack`, `alt-space` switches to `float`.

One-shot startup rules in `config.toml` send only the first Ghostty window to `T` and the first Safari window to `B`. Any later terminal or browser window stays on whichever session space you opened it from.

## Modifiers: `super` and `hyper`

Window-management chords use four modifier layers:

- `alt` for switching spaces, directional focus, cycling, and layouts
- `alt+shift` for moving windows across spaces or displays, warping into splits, and zoom
- `hyper` (`ctrl+alt+shift+cmd`) for swapping or nudging windows, resizing, float toggle, fullscreen, close, and service mode
- `super` (`cmd+alt+ctrl`) for split orientation, perpendicular split resize, and 4:3 float+center

Holding four physical modifiers is painful without remapping. In this setup, Karabiner-Elements maps `fn` to `hyper` while keeping `Fn+F1`..`F12` media keys working, and maps `CapsLock` held to `super` while keeping a quick tap as `CapsLock`. See the full [Karabiner setup](https://github.com/hmepas/dotfiles-base/blob/main/stow/macos-common/.config/karabiner/karabiner.json).

## Option 1: Hammerspoon

[obi.lua](obi.lua) is a single self-contained file. It talks to the `obi` binary asynchronously with no shell wrapper and no external scripts.

```sh
mkdir -p ~/.hammerspoon
cp examples/obi.lua ~/.hammerspoon/obi.lua
```

Add one line to `~/.hammerspoon/init.lua` and reload Hammerspoon:

```lua
require("obi")
```

Beyond plain `obi -m` calls, `obi.lua` includes:

- a live cheatsheet overlay on `alt+shift-/` generated from the active bindings
- `alt-a` app-launch mode and `hyper-;` service mode, both driving `obi`'s `mode_file` badge and a small which-key popup
- `alt-g` pulling Telegram's main window back to `G` if macOS reopened it on the wrong space, ignoring the invisible Media viewer and leaving pop-out chats alone
- `alt-w` focusing Bitwarden by window id through `obi`, avoiding the stale-bounds display jump caused by `launchOrFocus`
- `super-c` floating and centering the focused window in a 4:3 frame, and `alt-f` toggling Finder on the current space

## Option 2: `skhd` or `skhd.zig`

[skhdrc](skhdrc) mirrors the same keymap and works in both [asmvik/skhd](https://github.com/asmvik/skhd) and [jackielii/skhd.zig](https://github.com/jackielii/skhd.zig). It calls `obi -m` directly, including `obi`'s native `window --focus next|prev` and `window --resize grow|shrink`, so no helper scripts are needed.

```sh
mkdir -p ~/.config/skhd
cp examples/skhdrc ~/.config/skhd/skhdrc
skhd --restart-service
```

Modes in `skhdrc` write straight to `~/Library/Caches/obi/mode`, so `app_launch` and `service` light up the same mode badge in the `obi` bar.

## Keymap summary

| Keys | Action |
|---|---|
| `alt - 1..9` | Focus session space `1`..`9` |
| `alt - c m v t b` | Focus mnemonic space |
| `alt - g` | Launch or pull Telegram to `G` and focus |
| `alt - o` / `alt - w` / `alt - s` / `alt - f` | Obsidian, Bitwarden, Safari, Finder |
| `alt - tab` / ``alt - ` `` | Recent space / recent display |
| `alt+shift - 1..9`, `c m v t g b`, `o` | Move focused window to space, or park on `16` |
| `alt - h j k l` | Focus window by direction, `k`/`j` fall back to display and recent |
| `alt - n` / `alt - p` | Cycle all windows on the focused space, wrapping |
| `alt+shift - h j k l` | Warp window into split |
| `hyper - h j k l` | Swap in `bsp`, or nudge 100 px if floating |
| `hyper - =` / `hyper - -` | Grow or shrink along the window's split, or both axes if floating |
| `super - =` / `super - -` | Shrink or grow perpendicular split via `uncle` |
| `alt+shift - w` / `alt+shift - s` | Move window to display 2 / display 1 and follow |
| `alt - ,` / `alt - /` / `alt - space` | Rotate or enter `bsp` / `stack` / `float` |
| `hyper - f` / `super - s` | Toggle float / toggle split axis |
| `super - c` / `hyper - space` | Float and center 4:3 / center without resizing, Hammerspoon only |
| `alt+shift - f` / `hyper - return` | Zoom fullscreen / native fullscreen |
| `hyper - c` | Close focused window |
| `alt - a` / `hyper - ;` | App-launch mode / service mode, pauses bindings |
| `alt+shift - /` | Toggle live cheatsheet, Hammerspoon only |
