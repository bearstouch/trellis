#!/usr/bin/env bash
# Builds Trellis Mobile (Mobile/, MC-1) for the iOS Simulator, signed ad hoc (no team): an unsigned build has no
# application identifier, so the Keychain refuses it (errSecMissingEntitlement) and the app can't keep its link key.
# Generates Mobile/TrellisMobile.xcodeproj from Mobile/project.yml with xcodegen (`brew install xcodegen`), then fails on any warning in Trellis's own sources
# (Mobile/ and Sources/TrellisLink); the vendored SwiftTerm keeps its upstream iOS warnings (ThirdParty/SwiftTerm/PATCHES.md).
# Usage: scripts/build-ios.sh [--configuration Debug|Release]
set -euo pipefail
configuration="Debug"
if [[ "${1:-}" == "--configuration" ]]; then
  [[ -n "${2:-}" ]] || { echo "build-ios: --configuration needs Debug or Release" >&2; exit 64; }
  configuration="$2"
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v xcodegen >/dev/null || { echo "build-ios: xcodegen is required (brew install xcodegen)" >&2; exit 69; }
xcodegen generate --quiet --spec "$root/Mobile/project.yml" --project "$root/Mobile"
log="$root/.build/ios/build.log"
mkdir -p "$root/.build/ios"
set +e
xcodebuild -project "$root/Mobile/TrellisMobile.xcodeproj" -scheme TrellisMobile -configuration "$configuration" \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$root/.build/ios/DerivedData" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build >"$log" 2>&1
status=$?
set -e
grep -E "error:" "$log" | sort -u || true
if [[ $status -ne 0 ]]; then echo "build-ios: xcodebuild failed (log: $log)" >&2; exit "$status"; fi
if grep -E "^$root/(Mobile|Sources/TrellisLink)/[^:]+:[0-9]+:[0-9]+: warning:" "$log" | sort -u; then
  echo "build-ios: warnings in Trellis sources" >&2; exit 1
fi
echo "build-ios: TrellisMobile built for the iOS Simulator ($configuration)"
