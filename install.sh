#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
    echo "ClipShelf needs macOS 14 or later." >&2
    exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
    echo "Install Apple's developer tools when prompted, then run sh install.sh again."
    xcode-select --install
    exit 1
fi
echo "Building ClipShelf. Launch at Login defaults to on. You can turn it off in the clipboard menu."
sh build.sh
target="$HOME/Applications/ClipShelf.app"
mkdir -p "$HOME/Applications"
if pgrep -u "$(id -u)" -x ClipShelf >/dev/null; then
    osascript -e 'tell application id "local.clipshelf.ClipShelf" to quit' >/dev/null 2>&1 || pkill -TERM -u "$(id -u)" -x ClipShelf || true
    attempts=0
    while pgrep -u "$(id -u)" -x ClipShelf >/dev/null; do
        attempts=$((attempts + 1))
        if [ "$attempts" -gt 20 ]; then
            echo "Quit all running copies of ClipShelf, then run sh install.sh again." >&2
            exit 1
        fi
        sleep 0.5
    done
fi
ditto ClipShelf.app "$target"
codesign --verify --strict "$target"
open "$target"
echo "Look for the clipboard icon near the clock. Approve Login Items if macOS asks."
echo "For click-to-paste, allow ClipShelf in System Settings -> Privacy & Security -> Accessibility (if updating, re-toggle it there)."
