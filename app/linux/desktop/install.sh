#!/bin/sh
# Adds the app to this person's menu and to "Open with". Run it from the
# unpacked folder, which has to stay where it is.
set -e
here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
mkdir -p "$data/applications" "$data/icons/hicolor/192x192/apps"
cp "$here/universal-transfer.png" "$data/icons/hicolor/192x192/apps/"
sed "s|^Exec=.*|Exec=\"$here/universal_transfer\" %F|" "$here/universal-transfer.desktop" > "$data/applications/universal-transfer.desktop"
command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" || true
echo "Universal Transfer is in your menu now."
