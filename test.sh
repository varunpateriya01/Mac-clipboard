#!/bin/sh
set -eu
cd "$(dirname "$0")"

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

echo "Running ClipShelf core checks..."
swiftc -parse-as-library \
    Checks/Check.swift \
    Sources/ClipShelfCore/AppUpdater.swift \
    Sources/ClipShelfCore/ClipboardItem.swift \
    Sources/ClipShelfCore/ClipboardStore.swift \
    Sources/ClipShelfCore/ClipboardMonitor.swift \
    Sources/ClipShelfCore/PastePermission.swift \
    -o "$tmp_dir/clipshelf_check"
"$tmp_dir/clipshelf_check"

echo "Running Launch at Login checks..."
swiftc -parse-as-library \
    Checks/LoginCheck.swift \
    Sources/ClipShelfCore/LoginStartup.swift \
    -o "$tmp_dir/clipshelf_login_check"
"$tmp_dir/clipshelf_login_check"
