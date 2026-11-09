# Shared by ios-build.sh, ios-test.sh and sim-build.sh (sourced, not run).
# Plain swiftc, no Xcode project, no SwiftPM.

PLATE_MIN_OS=26.0
PLATE_FLAGS=(-swift-version 5 -parse-as-library -module-name Plate
  -framework SwiftUI -framework VisionKit -framework AVFoundation -framework MetricKit -framework Charts -framework HealthKit)

# Every app source, in a stable order. Sources/Core is pure Foundation (the logic tests compile it alone).
PLATE_SOURCES=()
while IFS= read -r f; do PLATE_SOURCES+=("$f"); done < <(find Sources -name '*.swift' | LC_ALL=C sort)
PLATE_CORE=()
while IFS= read -r f; do PLATE_CORE+=("$f"); done < <(find Sources/Core -name '*.swift' | LC_ALL=C sort)

# Secrets.swift (food server) and HealthSecrets.swift (health server) are gitignored, and Gala skips
# ignored files when it mirrors the project, so look for each in the project first and then in places
# outside the mirror on the Mac.
plate_secret_file() {
  local name="$1" override="$2" candidate
  for candidate in "./$name" "$override" "$HOME/.config/plate/$name" \
                   "/Volumes/BlenderBuild/Projects/food-tracker/app/$name"; do
    if [ -n "$candidate" ] && [ -f "$candidate" ]; then echo "$candidate"; return 0; fi
  done
  return 1
}
plate_secrets() { plate_secret_file Secrets.swift "${PLATE_SECRETS:-}"; }
plate_health_secrets() { plate_secret_file HealthSecrets.swift "${PLATE_HEALTH_SECRETS:-}"; }

# Placeholders for tests and simulator builds, which never need the real tokens.
# The health URL is unroutable on purpose, so a test run can't post to the real health service.
plate_placeholder_secrets() {
  printf 'enum Secrets {\n    static let serverURL = "https://crabcake.taildb44.ts.net:8445"\n    static let token = "placeholder"\n}\n' > "$1"
}
plate_placeholder_health_secrets() {
  printf 'import Foundation\n\nenum HealthSecrets {\n    static let url = URL(string: "https://127.0.0.1:9/ingest")!\n    static let token = "placeholder"\n}\n' > "$1"
}

# plate_assets <iphoneos|iphonesimulator> <app dir> <partial plist out>
# Compiles the asset catalog; the app icon is optional while it's being drawn.
plate_assets() {
  # actool runs in a shared daemon whose working directory isn't ours, so every path must be absolute.
  local platform="$1" app partial dir
  app="$(cd "$2" && pwd)"
  dir="$(cd "$(dirname "$3")" && pwd)"; partial="$dir/$(basename "$3")"
  local catalog="$PWD/Assets.xcassets"
  local icon=() set
  if [ -d Assets.xcassets/AppIcon.appiconset ]; then icon=(--app-icon AppIcon); else echo "note: no AppIcon.appiconset yet, building without an icon"; fi
  # Alternate icons (Settings → App Icon): each AppIcon-<ID>.appiconset goes into Assets.car, and actool
  # lists them under CFBundleIcons → CFBundleAlternateIcons in the partial Info.plist merged below.
  for set in Assets.xcassets/AppIcon-*.appiconset; do
    [ -d "$set" ] && icon+=(--alternate-app-icon "$(basename "$set" .appiconset)")
  done
  xcrun actool "$catalog" --compile "$app" --platform "$platform" --minimum-deployment-target "$PLATE_MIN_OS" \
    "${icon[@]}" --accent-color AccentColor --target-device iphone \
    --output-partial-info-plist "$partial" --errors --warnings --output-format human-readable-text
}
