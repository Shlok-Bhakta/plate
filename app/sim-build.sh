#!/usr/bin/env bash
# Builds Plate.app for the iOS simulator (debug), for visual QA: ./sim-build.sh [out-dir]
# Then: xcrun simctl install <udid> <out>/Plate.app && xcrun simctl launch <udid> app.marginallybetter.personalhealth -PlateDemo YES
set -euo pipefail
cd "$(dirname "$0")"
source ./build-env.sh

out="${1:-build/sim}"
mkdir -p "$out"
secrets="$(plate_secrets)" || { secrets="$out/Secrets.swift"; plate_placeholder_secrets "$secrets"; }
# The simulator never talks to the health service.
health_secrets="$out/HealthSecrets.swift"; plate_placeholder_health_secrets "$health_secrets"
app="$out/Plate.app"
rm -rf "$app"
mkdir -p "$app"
cp Info.plist "$app/Info.plist"
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$app/Info.plist"
plate_assets iphonesimulator "$app" "$out/assets.plist" > "$out/actool.log" || { cat "$out/actool.log"; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $out/assets.plist" "$app/Info.plist" >/dev/null

nice -n 10 xcrun --sdk iphonesimulator swiftc \
  -target "arm64-apple-ios${PLATE_MIN_OS}-simulator" \
  "${PLATE_FLAGS[@]}" \
  -Onone -g \
  -module-cache-path "$out/ModuleCache" \
  "${PLATE_SOURCES[@]}" "$secrets" "$health_secrets" \
  -o "$app/Plate"
codesign -f -s - "$app" >/dev/null 2>&1
echo "$app"
