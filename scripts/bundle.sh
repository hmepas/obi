#!/usr/bin/env bash
# Wrap a built obi binary into a signed obi.app. Usage: bundle.sh BINARY DEST.app [BUNDLE_ID]
# A different BUNDLE_ID (scripts/dev-run.sh uses com.hmepas.obi.dev) gets its own TCC entries.
# macOS 27.2+ gives the Wi-Fi SSID only to Location-authorized apps, and TCC permissions
# (Accessibility / Location) survive rebuilds only when signed with a real certificate
# instead of an ad-hoc signature (`-`), whose designated requirement is tied to cdhash.
# Set OBI_SIGN_IDENTITY to override automatic Keychain certificate discovery.
set -euo pipefail
BIN="$1"
APP="$2"
BUNDLE_ID="${3:-com.hmepas.obi}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/obi"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>obi</string>
    <key>CFBundleExecutable</key><string>obi</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSLocationUsageDescription</key><string>macOS requires Location access to show the Wi-Fi network name.</string>
    <key>NSLocationWhenInUseUsageDescription</key><string>macOS requires Location access to show the Wi-Fi network name.</string>
</dict>
</plist>
PLIST

SIGN_ID="${OBI_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  # The self-signed "obi Code Signing" identity is not trusted for the system (it does not
  # need to be), so look it up by name among all identities, by hash to avoid ambiguity.
  SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | awk '/"obi Code Signing"/ { print $2; exit }' || true)"
fi
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/1\) / { print $2; exit }' || true)"
fi
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="-"
fi

echo "signing $APP with: $SIGN_ID"
codesign --force --sign "$SIGN_ID" "$APP"
