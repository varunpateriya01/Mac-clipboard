#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=ClipShelf.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
install -m 755 "$bin/ClipShelf" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
