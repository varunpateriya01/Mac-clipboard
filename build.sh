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
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    repo_path=$(pwd)
    branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")
    [ "$branch" = "HEAD" ] && branch="main"
    commit=$(git rev-parse HEAD 2>/dev/null || echo "")
    /usr/bin/python3 -c 'import json, sys; print(json.dumps({"repoPath": sys.argv[1], "branch": sys.argv[2], "commit": sys.argv[3]}))' \
        "$repo_path" "$branch" "$commit" > "$app/Contents/Resources/build-info.json"
fi
install -m 755 "$bin/ClipShelf" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
