#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=ClipShelf.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
if [ -f Assets/AppIcon.icns ]; then
    cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
fi
install -m 755 "$bin/ClipShelf" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
