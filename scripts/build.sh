#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${SHOTSHELF_VERSION:-0.2.11}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected a numeric x.y.z version" >&2; exit 1; }
mkdir -p .build/local/modules
swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -O -module-cache-path .build/local/modules Sources/ShotShelf/*.swift -o .build/local/ShotShelf
APP="${SHOTSHELF_APP_PATH:-dist/ShotShelf.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/local/ShotShelf "$APP/Contents/MacOS/ShotShelf"
if [[ -f Resources/AppIcon.png ]]; then
    ICONSET=".build/local/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "$double" "$double" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
else
    echo "Note: Resources/AppIcon.png not found; building without a custom icon."
fi
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ShotShelf</string>
<key>CFBundleIdentifier</key><string>local.shotshelf.app</string>
<key>CFBundleName</key><string>ShotShelf</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSDocumentsFolderUsageDescription</key><string>Collect new screenshots from your chosen screenshot folder.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Collect new screenshots from your chosen screenshot folder.</string>
<key>NSDesktopFolderUsageDescription</key><string>Collect new screenshots from your chosen screenshot folder.</string>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE"
if [[ ! -f "$APP/Contents/Resources/AppIcon.icns" ]]; then
    /usr/libexec/PlistBuddy -c "Delete CFBundleIconFile" "$APP/Contents/Info.plist"
fi
SIGNING_IDENTITY="${SHOTSHELF_SIGNING_IDENTITY:-}"
if [[ -z "$SIGNING_IDENTITY" && -f .local/signing-identity ]]; then
    SIGNING_IDENTITY=$(cat .local/signing-identity)
    [[ "$SIGNING_IDENTITY" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo 'Invalid local signing certificate fingerprint.' >&2; exit 1; }
fi
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    echo "Development build: ad-hoc signing can require Screen Recording permission again after updates."
    codesign --force --sign - "$APP"
else
    # A missing configured identity must fail, never silently fall back to ad-hoc.
    # Local development certificates do not require an Apple timestamp service.
    if [[ -f .local/signing-identity && "$SIGNING_IDENTITY" == "$(cat .local/signing-identity)" ]]; then
        codesign --force --options runtime --timestamp=none --sign "$SIGNING_IDENTITY" "$APP"
    else
        codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$APP"
    fi
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP"
