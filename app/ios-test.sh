#!/usr/bin/env bash
# 1. Info.plist lint and bundle identity. 2. The app typechecks for a device.
# 3. Logic tests for Sources/Core on the Mac: serving scaling, nutrient sums, LWW merge, outbox persistence.
set -euo pipefail
cd "$(dirname "$0")"
source ./build-env.sh

: "${GALA_BUILD_DIR:=$(mktemp -d)}"
mkdir -p "$GALA_BUILD_DIR"
work="$(mktemp -d "${GALA_BUILD_DIR}/platetest.XXXXXX")"
trap 'rm -rf "$work"' EXIT

plutil -lint Info.plist
python3 - <<'PY'
import plistlib
info = plistlib.load(open("Info.plist", "rb"))
assert info["CFBundleIdentifier"] == "app.marginallybetter.plate", info["CFBundleIdentifier"]
assert info["CFBundleExecutable"] == "Plate"
assert info["CFBundleDisplayName"] == "Plate"
assert info["MinimumOSVersion"] == "26.0"
assert info["UIDeviceFamily"] == [1]
assert info["UISupportedInterfaceOrientations"] == ["UIInterfaceOrientationPortrait"]
assert info["NSCameraUsageDescription"]
assert "UIUserInterfaceStyle" not in info, "light and dark must both be allowed"
print("Info.plist ok")
PY

# Tests never need the real token.
secrets="$(plate_secrets)" || {
  secrets="$work/Secrets.swift"
  printf 'enum Secrets {\n    static let serverURL = "https://crabcake.taildb44.ts.net:8445"\n    static let token = "placeholder"\n}\n' > "$secrets"
}

nice -n 10 xcrun swiftc -typecheck -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target "arm64-apple-ios${PLATE_MIN_OS}" \
  "${PLATE_FLAGS[@]}" -module-cache-path "$GALA_BUILD_DIR/ModuleCache" "${PLATE_SOURCES[@]}" "$secrets"
echo "device typecheck ok"

cp Tests/LogicTests.swift "$work/main.swift"
nice -n 10 xcrun swiftc -swift-version 5 -module-cache-path "$GALA_BUILD_DIR/ModuleCache" \
  "${PLATE_CORE[@]}" "$work/main.swift" -o "$work/logic-tests"
"$work/logic-tests" | tee "${GALA_ARTIFACT_DIR:-$work}/logic-tests.txt"
