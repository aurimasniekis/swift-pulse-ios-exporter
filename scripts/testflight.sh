#!/usr/bin/env bash
# Archives the app (Release) and uploads it to App Store Connect, where it appears in TestFlight after processing.
#
# Needs a paid Apple Developer team in Config/Signing.local.xcconfig (DEVELOPMENT_TEAM), that team's Apple ID signed
# in to Xcode (Settings → Accounts), and an app record in App Store Connect with the same bundle identifier.
#
#   scripts/testflight.sh              archive and upload
#   scripts/testflight.sh --export     archive and export an .ipa to build/testflight/export, without uploading
#
# The build number defaults to the number of commits on HEAD, so every new commit uploads a new build. App Store
# Connect refuses a build number it has already seen: to upload again from the same commit, set BUILD_NUMBER.
set -euo pipefail

cd "$(dirname "$0")/.."

destination="upload"
case "${1:-}" in
  "") ;;
  --export) destination="export" ;;
  *) echo "usage: $0 [--export]" >&2; exit 64 ;;
esac

team=$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]\{10\}\).*/\1/p' \
  Config/Signing.local.xcconfig 2>/dev/null | head -n 1)
if [[ -z "$team" ]]; then
  echo "Set DEVELOPMENT_TEAM (a paid team) in Config/Signing.local.xcconfig." >&2
  exit 1
fi

build_number=${BUILD_NUMBER:-$(git rev-list --count HEAD)}
out=${OUT_DIR:-build/testflight}
archive="$out/PulseExporter.xcarchive"
rm -rf "$archive" "$out/export"
mkdir -p "$out"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "warning: the working tree has uncommitted changes; they are included in this build." >&2
fi

echo "Archiving build ${build_number}…"
xcodebuild archive \
  -project PulseExporter.xcodeproj \
  -scheme PulseExporter \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$build_number" \
  -quiet

cat > "$out/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
EOF

echo "Exporting (${destination})…"
xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportOptionsPlist "$out/ExportOptions.plist" \
  -exportPath "$out/export" \
  -allowProvisioningUpdates

version=$(/usr/libexec/PlistBuddy -c "Print ApplicationProperties:CFBundleShortVersionString" "$archive/Info.plist")
if [[ "$destination" == upload ]]; then
  echo "Uploaded $version ($build_number). It appears in App Store Connect → TestFlight once Apple has processed it."
else
  echo "Exported $version ($build_number) to $out/export."
fi
