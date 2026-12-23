# ClipShelf

A lightweight, energy-efficient clipboard history app for macOS 14+. Supports text, links, hex color swatches, Finder files, and screenshots with search, pinning, quick preview, and privacy filtering.

## Install

Already cloned the repo? Open Terminal in the repo folder and run **one command**:

```sh
sh install.sh
```

Starting from GitHub? Paste this command into Terminal to download and install ClipShelf:

```sh
git clone https://github.com/varunpateriya01/Mac-clipboard.git ClipShelf && cd ClipShelf && sh install.sh
```

The installer builds, installs, and opens ClipShelf. Look for the clipboard icon near the clock. **Launch at Login is on by default** on first launch. Approve it if macOS asks (you can manage it anytime in **System Settings → General → Login Items**).

## Features & Shortcuts

- **Open anywhere:** Press **Option + Command + V (`⌥⌘V`)** or click the menu bar clipboard icon.
- **Keyboard navigation:** Type to search immediately, use **↑ / ↓** to move selection, **Return** or click an item to paste repeatedly into the active app (stays open until you press **Esc**, click **Close**, or click outside), **`⌘1`–`⌘9`** to quick-paste top items, **`⌘P`** to pin/unpin, **`⌘⌫`** to delete, and **Esc** to clear search or close.
- **Filter & Preview:** Filter by **All**, **Pinned**, **Text**, **Links**, **Images**, or **Files**, and click the eye icon (or right-click → **Preview**) to view full text or images.
- **Privacy & Low Energy:** Automatically ignores concealed/transient pasteboard entries (such as password-manager copies), lazy-loads screenshots from disk only when needed, and uses coalesced adaptive timer wakeups with minimal background CPU.
- **Preferences:** Customize history cap (`50 / 100 / 250`), auto-expiration (`24h / 7d / Never`), paste-on-click, auto-close on copy, and item promotion from the gear menu.

History is stored locally without encryption (`0700`/`0600` POSIX permissions) in `~/Library/Application Support/ClipShelf/` (existing `SimpleClipboard` history is migrated automatically on first launch). Auto-pasting directly into another app requires macOS **Accessibility** permission; if macOS shows **"Allow Until Tomorrow"**, you can make it permanent under **System Settings → Privacy & Security → System & App Protection Override → ClipShelf** (or switch off **Paste directly on click** for copy-only mode).

### Development & Tests

```sh
sh test.sh
sh build.sh
```

## Updating

When a collaborator pushes new code to GitHub, ClipShelf checks the remote branch periodically (via `git ls-remote`, without API rate limits) and shows an **Update** button right in the header bar. Clicking **Update** runs `git pull --ff-only` and reinstalls `~/Applications/ClipShelf.app` automatically (you can also trigger **Check Updates** in the gear menu).

[Need help with setup or permissions?](TROUBLESHOOTING.md)
