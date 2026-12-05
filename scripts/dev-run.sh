#!/usr/bin/env bash
# Run obi as a separate dev instance: its own bundle (~/Applications/obi-dev.app, bundle id
# com.hmepas.obi.dev, so its own Accessibility grant), socket, state file, config and log.
# It does not touch the installed obi, its launchd agent or /opt/homebrew/bin/yabai.
#
#   scripts/dev-run.sh start    build, bundle, (re)start the dev instance
#   scripts/dev-run.sh stop     stop it
#   scripts/dev-run.sh restart  stop + start without rebuilding
#   scripts/dev-run.sh log      follow its log
#   scripts/dev-run.sh status   is it running, does the socket answer
#   scripts/dev-run.sh selftest [--live-swipe]   private API smoke test
#   scripts/dev-run.sh e2e [--spaces]            live end-to-end check (run on an empty space)
#
# Drive it with scripts/dev-bin/yabai (a yabai-compatible CLI for this instance).
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$HOME/Applications/obi-dev.app"
BIN="$APP/Contents/MacOS/obi"
CONFIG="${OBI_DEV_CONFIG:-$HOME/.config/obi/obi-wm-dev.toml}"
SOCKET="/tmp/obi-wm-dev_$USER.socket"
LOG="$HOME/Library/Logs/obi-dev.log"
STATE="~/Library/Application Support/obi/state-dev.json"

make_config() {
  [[ -f "$CONFIG" ]] && return
  mkdir -p "$(dirname "$CONFIG")"
  # The example config with the dev state file; everything else as in examples/config.toml.
  awk -v state="$STATE" '{ print } /^\[wm\]$/ { print "state_path = \"" state "\"" }' examples/config.toml > "$CONFIG"
  echo "created $CONFIG from examples/config.toml (edit it freely)"
}

stop() {
  pkill -f "$BIN" 2>/dev/null && echo "stopped dev instance" || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$BIN" >/dev/null || break; sleep 0.2; done
}

launch() {
  make_config
  : > "$LOG"
  # open(1) makes macOS attribute the Accessibility grant to obi-dev.app, not to the terminal.
  open -n -a "$APP" --env "OBI_WM_SOCKET=$SOCKET" --env "OBI_LOG=$LOG" --args --config "$CONFIG"
  for _ in $(seq 1 50); do [[ -S "$SOCKET" ]] && break; sleep 0.1; done
  echo "dev instance running: config=$CONFIG socket=$SOCKET log=$LOG"
  echo "first run: allow obi in System Settings > Privacy & Security > Accessibility (it activates within 2 s)"
}

case "${1:-start}" in
  start)
    /usr/bin/swift build -c release 2>&1 | grep -E "error|Build complete"
    stop
    scripts/bundle.sh .build/release/obi "$APP" com.hmepas.obi.dev
    launch
    ;;
  restart) stop; launch ;;
  stop) stop ;;
  log) exec tail -n 200 -f "$LOG" ;;
  status)
    pgrep -fl "$BIN" || echo "not running"
    OBI_WM_SOCKET="$SOCKET" "$BIN" -m query --spaces --space >/dev/null 2>&1 && echo "socket answers" || echo "socket does not answer"
    ;;
  selftest) shift; exec "$BIN" wm selftest "$@" ;;
  e2e) shift; OBI_WM_SOCKET="$SOCKET" exec "$BIN" wm e2e "$@" ;;
  *) echo "usage: $0 start|stop|restart|log|status|selftest|e2e"; exit 2 ;;
esac
