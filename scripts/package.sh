#!/usr/bin/env bash
# Build a signed obi.app and zip it as a release asset for the Homebrew formula.
# Usage: scripts/package.sh VERSION   -> .build/dist/obi-VERSION-arm64.zip
# Signing happens here, not in `brew install`: Homebrew's build sandbox cannot read the
# login keychain, so a source build there would fall back to an ad hoc signature.
# The zip holds LICENSE next to obi.app so Homebrew does not descend into obi.app on unpack.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: package.sh VERSION}"
DIST=.build/dist
/usr/bin/swift build -c release 2>&1 | grep -E "error|Build complete"
rm -rf "$DIST/stage"
mkdir -p "$DIST/stage"
scripts/bundle.sh .build/release/obi "$DIST/stage/obi.app"
cp LICENSE "$DIST/stage/"
ZIP="$DIST/obi-$VERSION-arm64.zip"
rm -f "$ZIP"
(cd "$DIST/stage" && ditto -c -k --norsrc . "../$(basename "$ZIP")")
codesign --verify --strict "$DIST/stage/obi.app"
echo "$ZIP"
shasum -a 256 "$ZIP"
