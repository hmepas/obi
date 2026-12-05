# Testing obi

Four layers, from cheap and automatic to slow and manual. Each one catches a different
class of bug; none of them replaces the others.

| Layer | Command | Touches the real system | Catches |
|---|---|---|---|
| Simulation and unit tests | `swift test` | no | model and layout logic, event ordering, rule timing, space-switch state machine, command contract, regressions in incrementality |
| Socket contract | part of `swift test` | no | the exact `yabai -m` chains Hammerspoon and the helper scripts run, exit codes, JSON fields |
| Private API smoke test | `obi wm selftest [--live-swipe]` | reads only (swipe optional) | macOS updates breaking SkyLight / AX symbols, remote-token AX lookup, permissions |
| Live end-to-end | `obi wm e2e [--spaces]` | its own test windows, current space layout | real AX behaviour: tiling, swap, float, stack, focus, close, model vs reality, latency |
| Manual checklist | below | everything | what only a human sees: flicker, focus feel, real apps, Mission Control, displays |

## 1. Simulation and unit tests (`swift test`)

`Tests/ObiWMCoreTests/FakeWorld.swift` is a small simulated macOS. It holds the ground truth
(displays, spaces, windows, z-order, focus) and answers the same `SystemBackend` protocol the
real backend implements. It deliberately reproduces what made the first version fail and what a
synchronous fake hides:

- dock swipes finish later, on `pump()`, or never (`gestureMode = .dropped`);
- setting a frame echoes a frame-changed event, like AX does;
- terminals snap their height to a character grid (`cell:`);
- focusing a window on a hidden space makes "macOS" switch spaces on its own;
- an app can launch with windows that never send a window-created event;
- a focus event can arrive before the window-created event;
- an app can refuse to close a window;
- every backend call is counted, so tests can assert that events stay incremental
  (`listAllWindows` must be called once, at start).

`Harness` wires a world, a manual clock and a controller, and `checkInvariants()` checks after
every step that:

- every window that exists is in the model, on the right space, and nothing extra is;
- focus and the active space match the system;
- no space switch is left pending;
- each layout tree holds exactly the windows that should be tiled on that space;
- visible tiled spaces are really laid out: frames read back from the world, not from the
  model, are inside the usable area, stacks share one frame, BSP tiles do not overlap.

`SimulationTests` runs seeded random sessions (users clicking and swiping, apps opening,
closing, launching, hiding, minimizing, CLI commands) and checks the invariants after every
step. On failure it prints the seed and the last 25 actions. Default 24 seeds; soak with:

```sh
OBI_SIM_SEEDS=500 swift test --filter SimulationTests
```

Scenario tests in `WMControllerTests` pin down specific behaviour: rules for windows present at
app launch, rules when focus comes before creation, queued space requests, lost swipes, hidden
spaces laid out when shown, grid-snapping terminals left alone, refused close, focus follows a
window moved with `--focus`, display focus, persistence, borders, rebalancing.

What it cannot catch: anything where real macOS behaves differently from the simulation. When a
live bug shows up, first teach `FakeWorld` the behaviour that caused it, write the failing test,
then fix.

## 2. Socket contract

`SocketIntegrationTests` starts the real Unix socket server over a `FakeWorld` and replays the
Hammerspoon flows (`tryCmd` fallbacks, `seq` chains from `apps.lua`, `--focus next|prev`,
`--resize grow|shrink`) and the helper scripts (`finder-toggle.sh`, `new-ghostty-window.sh`).
`CommandDispatcherTests` covers JSON output and exit codes the fallbacks depend on: focus at an
edge fails, `--swap` on a floating window fails, `--rotate` outside BSP fails, focusing the
current space fails.

## 3. Private API smoke test

```sh
scripts/dev-run.sh selftest                # read-only
scripts/dev-run.sh selftest --live-swipe   # one swipe and back
```

Checks Accessibility and event-posting permission, every private symbol, display and space
discovery, window enumeration, and how many windows on hidden spaces got an AX handle through
the remote-token lookup. Run it first after every macOS update.

## 4. Live end-to-end

Needs a running obi (yabai stopped) and an empty space:

```sh
scripts/dev-run.sh start          # the dev instance
# switch to an empty space, e.g. s16
scripts/dev-run.sh e2e --spaces
```

Against the installed obi: `obi wm e2e --spaces`.

The command opens two windows of its own and drives obi over the socket like Hammerspoon does:
BSP split on open, swap, float and back, stack, focus, stack navigation, moving a window to
another space and back (the daemon moving another process's window, checked with WindowServer),
close through obi and expansion of the survivor. It checks the windows' real frames as AppKit reports them and
compares them with obi's model. It prints timings (time to track a new window, to split, to
expand on close, query round trip, space switch). It restores the space layout at the end.

## 5. Manual checklist

Run with yabai and borders stopped, Hammerspoon pointed at obi (see the README, "Trying it next
to yabai"). Watch `scripts/dev-run.sh log` in a terminal on another display or space: every
tree change, layout, rule, move and space switch is logged with a reason.

Startup
- [ ] obi starts in under a second with your usual apps open (log: `wm: started ... in N ms`).
- [ ] Windows on the current space are tiled at once; windows on other spaces are tiled the
      first time you visit them, without flicker on the current space.
- [ ] Spaces carry your labels (`yabai -m query --spaces | jq -r '.[].label'`).

Space switching
- [ ] `alt-1..9`, `alt-c/m/v/t/g/b`: instant, lands on the right space, no animation.
- [ ] Press two space keys quickly (`alt-1` `alt-3`): ends on the second, no bounce back.
- [ ] `alt-tab` (`space --focus recent`) toggles between the last two spaces.
- [ ] After a switch, the window you used last on that space has focus (macOS picks it, obi
      does not force an arbitrary one).
- [ ] Switching to an empty space: no border left on the previous space, `alt-h/l` do nothing.
- [ ] Trackpad swipe between spaces keeps the bar and `recent` correct.

Windows
- [ ] Open a window (Ghostty `cmd-n`): tiled immediately, other windows reflow once.
- [ ] Close it: the others take the space immediately.
- [ ] `alt-h/j/k/l` focus, `alt+shift-h/j/k/l` warp, `hyper-h/j/k/l` swap (floating: moves).
- [ ] `alt-n`/`alt-p` cycle the stack; `alt+shift-n/p` cycle all windows of the space.
- [ ] `hyper-f` float toggle, `alt+shift-f` zoom, `hyper-return` native fullscreen and back.
- [ ] `alt+shift-1..9`: window goes to that space, focus stays on the current space.
- [ ] Window moved with follow (apps.lua `seq` flows): you end on the target space with the
      window focused.
- [ ] Drag a tiled window with the mouse and let go: it returns to its tile.
- [ ] Ghostty / iTerm keep their size after a relayout (no repeated resize, no jitter).
- [ ] Chrome / an Electron app resize instantly, without animation.
- [ ] Minimize and restore a window, hide and unhide an app (`cmd-h`): layout follows.

Rules
- [ ] Launch Telegram: it lands on `sG` (also when it is the first window after launch).
- [ ] Finder, System Settings, Raycast stay floating and never reflow tiled windows.
- [ ] Outlook mail and calendar windows go to `sM` / `sC`.
- [ ] First Ghostty window after obi starts goes to `sT` (one-shot), the next ones stay.

Bar and border
- [ ] Bar shows the right active space and windows, clicks focus spaces and windows.
- [ ] Border follows the focused window while moving and resizing, hides in Mission Control,
      native fullscreen and on blacklisted apps.

Robustness
- [ ] Make an app hang (or open a heavy app while it is busy launching): obi and the bar stay
      responsive; at most a one-second hiccup for commands that touch that app.
- [ ] Sleep and wake: windows and spaces still match (log: `resync(wake)`).
- [ ] Plug and unplug the external display: spaces rebalance once, windows go back to their
      labelled spaces.
- [ ] Mission Control open and close: no relayout while it is open, border hidden.
