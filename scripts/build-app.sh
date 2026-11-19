#!/bin/bash
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."

# Build outside the project: iCloud-synced folders (Desktop/Documents) corrupt SwiftPM's
# build database ("disk I/O error") and can leave a stale binary behind.
SCRATCH="${MSYNC_SCRATCH:-$HOME/Library/Caches/MultiSpeakerSync/build}"
swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" --product MultiSpeakerSyncApp
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --scratch-path "$SCRATCH" --show-bin-path)"

APP="build/MultiSpeaker Sync.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MultiSpeakerSyncApp" "$APP/Contents/MacOS/MultiSpeakerSync"
cp App/Info.plist "$APP/Contents/Info.plist"
cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Info.plist carries Xcode's $(EXECUTABLE_NAME) placeholder: replace it (adds the key if missing).
plutil -replace CFBundleExecutable -string MultiSpeakerSync "$APP/Contents/Info.plist"

# iCloud-synced folders add Finder extended attributes that codesign rejects (sometimes
# re-added right after clearing), so clear and retry a few times.
for attempt in 1 2 3 4 5; do
    xattr -cr "$APP"
    if codesign --force --options runtime --entitlements App/MultiSpeakerSync.entitlements -s - "$APP"; then break; fi
    [ "$attempt" = 5 ] && exit 1
    sleep 1
done
echo "$(pwd)/$APP"
