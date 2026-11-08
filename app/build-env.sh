# Shared by ios-build.sh, ios-test.sh and sim-build.sh (sourced, not run).
# Plain swiftc, no Xcode project, no SwiftPM.

PLATE_MIN_OS=26.0
PLATE_FLAGS=(-swift-version 5 -parse-as-library -module-name Plate
  -framework SwiftUI -framework VisionKit -framework AVFoundation -framework MetricKit -framework Charts)

# Every app source, in a stable order. Sources/Core is pure Foundation (the logic tests compile it alone).
PLATE_SOURCES=()
while IFS= read -r f; do PLATE_SOURCES+=("$f"); done < <(find Sources -name '*.swift' | LC_ALL=C sort)
PLATE_CORE=()
while IFS= read -r f; do PLATE_CORE+=("$f"); done < <(find Sources/Core -name '*.swift' | LC_ALL=C sort)

# Secrets.swift is gitignored, and Gala skips ignored files when it mirrors the project, so look for it
# in the project first and then in places outside the mirror on the Mac.
plate_secrets() {
  local candidate
  for candidate in "./Secrets.swift" "${PLATE_SECRETS:-}" "$HOME/.config/plate/Secrets.swift" \
                   "/Volumes/BlenderBuild/Projects/food-tracker/app/Secrets.swift"; do
    if [ -n "$candidate" ] && [ -f "$candidate" ]; then echo "$candidate"; return 0; fi
  done
  return 1
}

# plate_assets <iphoneos|iphonesimulator> <app dir> <partial plist out>
# Compiles the asset catalog; the app icon is optional while it's being drawn.
plate_assets() {
  # actool runs in a shared daemon whose working directory isn't ours, so every path must be absolute.
  local platform="$1" app partial dir
  app="$(cd "$2" && pwd)"
  dir="$(cd "$(dirname "$3")" && pwd)"; partial="$dir/$(basename "$3")"
  local catalog="$PWD/Assets.xcassets"
  local icon=()
  if [ -d Assets.xcassets/AppIcon.appiconset ]; then icon=(--app-icon AppIcon); else echo "note: no AppIcon.appiconset yet, building without an icon"; fi
  xcrun actool "$catalog" --compile "$app" --platform "$platform" --minimum-deployment-target "$PLATE_MIN_OS" \
    "${icon[@]}" --accent-color AccentColor --target-device iphone \
    --output-partial-info-plist "$partial" --errors --warnings --output-format human-readable-text
}
