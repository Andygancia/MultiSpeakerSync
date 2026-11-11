#!/bin/bash
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64 --product MultiSpeakerSyncApp
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

APP="build/MultiSpeaker Sync.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MultiSpeakerSyncApp" "$APP/Contents/MacOS/MultiSpeakerSync"
cp App/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleExecutable string MultiSpeakerSync" "$APP/Contents/Info.plist"

# iCloud-synced folders add Finder extended attributes that codesign rejects.
xattr -cr "$APP"
codesign --force --options runtime --entitlements App/MultiSpeakerSync.entitlements -s - "$APP"
echo "$(pwd)/$APP"
