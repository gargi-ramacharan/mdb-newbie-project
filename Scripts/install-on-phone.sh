#!/bin/zsh
# Builds Relive with a free Apple ID (personal team) and installs it on the plugged-in iPhone.
# Free-team builds stop opening after 7 days; run this again to refresh.
# Invite links opening the app are left out: free teams can't sign Associated Domains.
#
# Usage: Scripts/install-on-phone.sh <TEAM_ID> [bundle id]
#   TEAM_ID: your personal team's ID (Xcode > Settings > Accounts, or the error Xcode prints).
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM="${1:?Pass your team ID: Scripts/install-on-phone.sh <TEAM_ID>}"
BUNDLE="${2:-com.${USER}.relive}"
OUT="build/phone"
# An empty entitlements file: leaving the setting blank still makes Xcode ask for the paid features.
mkdir -p "$OUT"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict/></plist>\n' > "$OUT/Free.entitlements"

DEVICE=$(xcrun devicectl list devices 2>/dev/null | grep physical | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1 || true)
[[ -n "$DEVICE" ]] || { echo "No iPhone found. Plug it in, unlock it and tap Trust."; exit 1; }

xcodebuild -project Relive.xcodeproj -scheme Relive -configuration Debug \
  -destination "id=$DEVICE" -derivedDataPath "$OUT" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE" \
  CODE_SIGN_ENTITLEMENTS="$OUT/Free.entitlements" \
  build | grep -E "error:|warning: .*sign|BUILD" || true

APP="$OUT/Build/Products/Debug-iphoneos/Relive.app"
[[ -d "$APP" ]] || { echo "Build failed; see errors above."; exit 1; }
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE" || \
  echo "Installed. If it won't open: Settings > General > VPN & Device Management > trust your Apple ID."
