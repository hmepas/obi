#!/usr/bin/env bash
# Build release, install obi.app to ~/Applications and (re)start the launchd agent.
# bundle.sh recreates the bundle from scratch: overwriting the inode of a running/cached
# executable makes the kernel SIGKILL every new launch (code-signing page invalidation).
set -euo pipefail
cd "$(dirname "$0")/.."
# A second launchd agent next to the Homebrew service means two obi instances fighting.
# Ship to a Homebrew install with a release instead (README, "Releases").
if launchctl print "gui/$(id -u)/sh.brew.obi" >/dev/null 2>&1; then
  echo "deploy.sh: the Homebrew service sh.brew.obi is loaded; release a new version instead" >&2
  echo "  (or 'brew services stop obi' first, or use scripts/dev-run.sh)" >&2
  exit 1
fi
DEST="$HOME/Applications/obi.app"
if [[ $# -gt 0 && "$1" != --* ]]; then
  DEST="$1"
  shift
fi
/usr/bin/swift build -c release 2>&1 | grep -E "error|Build complete"
mkdir -p "$(dirname "$DEST")"
scripts/bundle.sh .build/release/obi "$DEST"
"$DEST/Contents/MacOS/obi" install
