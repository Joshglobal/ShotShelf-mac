#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="${SHOTSHELF_APP_PATH:-dist/ShotShelf.app}"
[[ -x "$SOURCE/Contents/MacOS/ShotShelf" ]] || { echo 'Run scripts/build.sh first.' >&2; exit 1; }
codesign --verify --deep --strict "$SOURCE"
DESTINATION="$HOME/Applications/ShotShelf.app"
if [[ -d "$DESTINATION" ]]; then
    OLD_SIGNATURE=$(codesign -dv "$DESTINATION" 2>&1)
    NEW_SIGNATURE=$(codesign -dv "$SOURCE" 2>&1)
    if [[ "$OLD_SIGNATURE" != *"Signature=adhoc"* && "$NEW_SIGNATURE" == *"Signature=adhoc"* ]]; then
        echo 'Refusing to replace a certificate-signed app with an ad-hoc build. Set SHOTSHELF_SIGNING_IDENTITY to your existing identity.' >&2
        exit 1
    fi
fi
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
# Refuse to replace a running bundle: the user can quit it normally before retrying.
if pgrep -x ShotShelf >/dev/null; then echo 'Quit ShotShelf before installing the new app.' >&2; exit 1; fi
# Stage on the destination volume so replacement cannot merge stale resources.
STAGE=$(mktemp -d "$HOME/Applications/.shotshelf-install.XXXXXXXX")
cleanup() {
    if [[ -d "$STAGE/previous.app" && ! -e "$DESTINATION" ]]; then
        mv "$STAGE/previous.app" "$DESTINATION" || return
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT
ditto "$SOURCE" "$STAGE/ShotShelf.app"
codesign --verify --deep --strict "$STAGE/ShotShelf.app"
if [[ -d "$DESTINATION" ]]; then mv "$DESTINATION" "$STAGE/previous.app"; fi
mv "$STAGE/ShotShelf.app" "$DESTINATION"
install -m 755 scripts/shotshelf "$HOME/.local/bin/shotshelf"
echo 'Installed ~/Applications/ShotShelf.app and ~/.local/bin/shotshelf.'
echo 'If ~/.local/bin is not on PATH, use that full launcher path. Run shotshelf connect.'
