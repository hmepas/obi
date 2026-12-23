#!/usr/bin/env bash
# Ship obi X.Y.Z to the Homebrew install: test, bump, tag, push, package, GitHub release,
# formula update, brew upgrade, service restart. Every step is skipped when already done, so
# a rerun continues where a failed run stopped. Without X.Y.Z the version is the next patch
# after the one in Sources/obi/main.swift, or that one itself when its tag is missing or at
# HEAD (an earlier run bumped it and stopped).
# Usage: scripts/release.sh [X.Y.Z] [NOTES]   (without NOTES GitHub generates the release notes)
set -euo pipefail
cd "$(dirname "$0")/.."

MAIN_SWIFT=Sources/obi/main.swift
FORMULAE="$HOME/projects/formulae"
BREW_OBI=/opt/homebrew/bin/obi
BREW_APP_BIN=/opt/homebrew/opt/obi/obi.app/Contents/MacOS/obi
DEV_BIN="$HOME/Applications/obi-dev.app/Contents/MacOS/obi"

die() { echo "release: $*" >&2; exit 1; }

if [[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  VERSION="$1"
  NOTES="${2:-}"
else
  # A mistyped version (0.3, v0.2.6) must not pass as release notes.
  [[ ! "${1:-}" =~ ^v?[0-9.]+$ ]] || die "version must look like X.Y.Z, got '$1'"
  NOTES="${1:-}"
  CURRENT="$(sed -n -E 's/.*print\("obi-wm ([0-9]+\.[0-9]+\.[0-9]+)"\).*/\1/p' "$MAIN_SWIFT" | head -n 1)"
  [[ -n "$CURRENT" ]] || die "no print(\"obi-wm X.Y.Z\") line in $MAIN_SWIFT"
  if CURRENT_SHA="$(git rev-parse -q --verify "refs/tags/v$CURRENT^{commit}")" \
      && [[ "$CURRENT_SHA" != "$(git rev-parse HEAD)" ]]; then
    VERSION="${CURRENT%.*}.$(( ${CURRENT##*.} + 1 ))"
    echo "==> version $VERSION (next patch after $CURRENT)"
  else
    VERSION="$CURRENT"
    echo "==> version $VERSION (resuming)"
  fi
fi
TAG="v$VERSION"
VERSION_LINE="print(\"obi-wm $VERSION\")"
ZIP=".build/dist/obi-$VERSION-arm64.zip"

echo "==> preflight"
command -v gh >/dev/null || die "gh is not on PATH"
command -v brew >/dev/null || die "brew is not on PATH"
[[ "$(git branch --show-current)" == main ]] || die "obi is not on branch main"
[[ -z "$(git status --porcelain)" ]] || die "obi working tree is not clean"
[[ -d "$FORMULAE/.git" ]] || die "no formulae checkout at $FORMULAE"
[[ "$(git -C "$FORMULAE" branch --show-current)" == main ]] || die "$FORMULAE is not on branch main"
[[ -z "$(git -C "$FORMULAE" status --porcelain)" ]] || die "$FORMULAE working tree is not clean"
git -C "$FORMULAE" pull --ff-only || die "cannot fast-forward $FORMULAE to its remote"

echo "==> swift test"
if ! /usr/bin/swift test 2>&1 | grep -E "error:|failed|recorded an issue|Executed [0-9]+ test|Test run with"; then
  die "swift test failed"
fi

echo "==> bump $MAIN_SWIFT to $VERSION"
if grep -qF "$VERSION_LINE" "$MAIN_SWIFT"; then
  echo "already $VERSION"
else
  sed -i '' -E "s/print\(\"obi-wm [0-9]+\.[0-9]+\.[0-9]+\"\)/print(\"obi-wm $VERSION\")/" "$MAIN_SWIFT"
  grep -qF "$VERSION_LINE" "$MAIN_SWIFT" || die "could not set the version line in $MAIN_SWIFT"
  git commit -q -m "obi $VERSION" -- "$MAIN_SWIFT"
fi

echo "==> tag $TAG and push"
HEAD_SHA="$(git rev-parse HEAD)"
if TAG_SHA="$(git rev-parse -q --verify "refs/tags/$TAG^{commit}")"; then
  [[ "$TAG_SHA" == "$HEAD_SHA" ]] || die "$TAG points at $TAG_SHA, HEAD is $HEAD_SHA"
else
  git tag "$TAG"
fi
git push origin main "$TAG"

echo "==> package"
scripts/package.sh "$VERSION"

echo "==> GitHub release $TAG"
if gh release view "$TAG" >/dev/null 2>&1; then
  echo "release $TAG exists, not uploading again"
elif [[ -n "$NOTES" ]]; then
  gh release create "$TAG" "$ZIP" --title "$TAG" --notes "$NOTES"
else
  gh release create "$TAG" "$ZIP" --title "$TAG" --generate-notes
fi

echo "==> formula"
(cd "$FORMULAE" && scripts/update-formula.sh obi "$VERSION")
if ! git -C "$FORMULAE" diff --quiet -- Formula/obi.rb; then
  git -C "$FORMULAE" commit -q -m "obi $VERSION" -- Formula/obi.rb
fi
git -C "$FORMULAE" push

echo "==> install"
brew update
# Not fatal: obi already at this version must not stop a rerun; the version check below decides.
brew upgrade obi || true
scripts/dev-run.sh stop
brew services restart obi

echo "==> verify"
FOUND="$("$BREW_OBI" --version 2>&1 || true)"
[[ "$FOUND" == "obi-wm $VERSION" ]] || die "expected '$BREW_OBI --version' to print 'obi-wm $VERSION', found '$FOUND'"
for _ in $(seq 1 25); do pgrep -f "$BREW_APP_BIN" >/dev/null && break; sleep 0.2; done
pgrep -f "$BREW_APP_BIN" >/dev/null || die "expected the brew obi service running ($BREW_APP_BIN), found no such process"
if pgrep -f "$DEV_BIN" >/dev/null; then
  die "expected no dev instance, found one running ($DEV_BIN)"
fi
echo "obi $VERSION released, installed and running ($BREW_APP_BIN)"
