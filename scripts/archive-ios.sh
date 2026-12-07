#!/usr/bin/env bash
# Archives Trellis Mobile (Mobile/) for TestFlight with automatic signing, and exports it for App Store Connect.
# Needs: Xcode signed in to the team's Apple account (Settings → Accounts), and an app record for
# com.bearstouch.trellis.mobile in App Store Connect. -allowProvisioningUpdates lets Xcode create the Apple Distribution
# certificate and the App Store profile in that account if they're missing.
# Usage: TRELLIS_IOS_TEAM=<team id> scripts/archive-ios.sh --build <number> [--upload]
#   --build   CFBundleVersion, higher than any build already uploaded for this version
#   --upload  send the export to App Store Connect (TestFlight) instead of writing an .ipa to .build/ios/export
set -euo pipefail
team="${TRELLIS_IOS_TEAM:-}"; build=""; upload=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --build) build="${2:-}"; shift 2 ;;
    --upload) upload=1; shift ;;
    *) echo "archive-ios: unknown argument $1" >&2; exit 64 ;;
  esac
done
[[ -n "$team" ]] || { echo "archive-ios: set TRELLIS_IOS_TEAM to the Apple team ID" >&2; exit 64; }
[[ "$build" =~ ^[0-9]+$ ]] || { echo "archive-ios: --build needs a number" >&2; exit 64; }
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v xcodegen >/dev/null || { echo "archive-ios: xcodegen is required (brew install xcodegen)" >&2; exit 69; }
xcodegen generate --quiet --spec "$root/Mobile/project.yml" --project "$root/Mobile"
out="$root/.build/ios"; archive="$out/TrellisMobile.xcarchive"
mkdir -p "$out"; rm -rf "$archive" "$out/export"
xcodebuild -project "$root/Mobile/TrellisMobile.xcodeproj" -scheme TrellisMobile -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$out/DerivedData-release" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic CURRENT_PROJECT_VERSION="$build" \
  archive >"$out/archive.log" 2>&1 || { grep -E "error:" "$out/archive.log" | sort -u; echo "archive-ios: archive failed (log: $out/archive.log)" >&2; exit 1; }
destination="export"; [[ $upload -eq 1 ]] && destination="upload"
cat >"$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$out/ExportOptions.plist" -exportPath "$out/export" \
  -allowProvisioningUpdates >"$out/export.log" 2>&1 || { grep -E "error:" "$out/export.log" | sort -u; echo "archive-ios: export failed (log: $out/export.log)" >&2; exit 1; }
if [[ $upload -eq 1 ]]; then echo "archive-ios: build $build uploaded; it appears in TestFlight once App Store Connect has processed it"
else echo "archive-ios: build $build exported to $out/export"; fi
