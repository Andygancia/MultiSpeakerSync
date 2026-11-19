#!/bin/bash
# Builds the app, installs it in /Applications and puts a shortcut on the Desktop.
# Re-run after every update: the Desktop shortcut keeps pointing at the installed copy.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh

SRC="build/MultiSpeaker Sync.app"
DEST="/Applications/MultiSpeaker Sync.app"
LINK="$HOME/Desktop/MultiSpeaker Sync"

osascript -e 'quit app "MultiSpeaker Sync"' >/dev/null 2>&1 || true
rm -rf "$DEST"
ditto "$SRC" "$DEST"
# Refresh Finder/Dock icon caches for the new bundle.
touch "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true

ln -sfn "$DEST" "$LINK"
echo "Installata: $DEST"
echo "Collegamento sulla Scrivania: $LINK"
