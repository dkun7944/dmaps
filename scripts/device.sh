#!/bin/zsh
# Build, install and launch DMaps on the connected iPhone.
set -e
cd "$(dirname $0)/.."
xcodegen generate -q
xcodebuild -project DMaps.xcodeproj -scheme DMaps -configuration Debug -destination "generic/platform=iOS" \
  -derivedDataPath build/dev -allowProvisioningUpdates build | grep -E "^/.*: error:|^\*\* BUILD" || true
DEV=${DEV:-$(xcrun devicectl list devices | awk '/connected/ && !/no DDI/ {print $3; exit}')}
[ -n "$DEV" ] || { echo "No connected device"; exit 1; }
xcrun devicectl device install app --device "$DEV" "$PWD/build/dev/Build/Products/Debug-iphoneos/DMaps.app" | tail -1
xcrun devicectl device process launch --device "$DEV" com.codalabs.dmaps | tail -1
