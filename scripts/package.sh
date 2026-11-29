#!/bin/bash
# Build ShotShelf.app and zip it for a GitHub Release.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/ShotShelf.app/Contents/Info.plist)
ZIP="dist/ShotShelf-${VERSION}-$(uname -m).zip"
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --keepParent dist/ShotShelf.app "$ZIP"
echo "Packaged $ZIP"
