#!/usr/bin/env bash
# Gala recipe: builds an unsigned device IPA (Payload/Plate.app) into $GALA_ARTIFACT_DIR.
# No entitlements file: Gala signs with the "Personal Health Development" profile (the exact match for
# app.marginallybetter.personalhealth) and applies that profile's entitlements, HealthKit included.
set -euo pipefail
cd "$(dirname "$0")"

: "${GALA_BUILD_DIR:?Gala Engine sets this}"
: "${GALA_ARTIFACT_DIR:?Gala Engine sets this}"
source ./build-env.sh

secrets="$(plate_secrets)" || { echo "error: Secrets.swift not found (app/, \$PLATE_SECRETS or ~/.config/plate/)"; exit 1; }
echo "using secrets from $secrets"
health_secrets="$(plate_health_secrets)" || { echo "error: HealthSecrets.swift not found (app/, \$PLATE_HEALTH_SECRETS or ~/.config/plate/)"; exit 1; }
echo "using health secrets from $health_secrets"

sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "$GALA_BUILD_DIR" "$GALA_ARTIFACT_DIR"
work="$(mktemp -d "${GALA_BUILD_DIR}/plate.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Payload/Plate.app"
mkdir -p "$app"
cp Info.plist "$app/Info.plist"
plate_assets iphoneos "$app" "$work/assets.plist"
/usr/libexec/PlistBuddy -c "Merge $work/assets.plist" "$app/Info.plist"

nice -n 10 xcrun --sdk iphoneos swiftc \
  -sdk "$sdk" \
  -target "arm64-apple-ios${PLATE_MIN_OS}" \
  "${PLATE_FLAGS[@]}" \
  -O \
  -module-cache-path "$GALA_BUILD_DIR/ModuleCache" \
  "${PLATE_SOURCES[@]}" "$secrets" "$health_secrets" \
  -o "$app/Plate"

(cd "$work" && zip -qry "$GALA_ARTIFACT_DIR/Plate-unsigned.ipa" Payload)
echo "built $GALA_ARTIFACT_DIR/Plate-unsigned.ipa"
