# ClipShelf troubleshooting

[Back to setup](README.md)

| Problem | What to try |
| --- | --- |
| Two clipboard icons | Use Activity Monitor to quit both ClipShelf processes. Open only the installed copy in Applications. Enable Launch at Login on that copy. |
| No Dock icon | This is expected. Look near the clock or press Option + Command + V. If neither works, open ClipShelf from Applications. |
| Shortcut doesn't work | Try the menu bar icon. Quit duplicate copies and check whether another app uses the same shortcut. Reopen ClipShelf after resolving the conflict. |
| History is empty | Clear the search field, copy fresh text and wait one second. Check any clipboard permission prompt. |
| Screenshot is missing | Hold Control with the screenshot shortcut to copy the image to the clipboard. Clear the search field. |
| History won't save | Check free disk space and access to the storage folder. If the index is damaged, Clear All resets it and deletes saved history. |
| Login toggle needs approval | Check Login Items in System Settings. Keep the app in its installed location. |

## Build or launch problems

- **Developer tools missing?** Run `xcode-select --install`, finish installation, then retry the command that failed.
- **Can’t find install.sh?** Open the extracted folder containing Package.swift and build.sh. If install.sh is missing, download the latest ZIP or ask the sender for the updated files.
- **Mac blocks the downloaded app?** The supplied build is locally signed for Apple silicon. Build from trusted source on your Mac using the README commands.
- **Deleted text still pastes?** ClipShelf clears its own history. Copy harmless text to replace the Mac’s current clipboard.
- **Need the storage folder?** In Finder press Shift + Command + G and enter `~/Library/Application Support/SimpleClipboard/`. Avoid editing files while ClipShelf runs.

## Uninstall

Disable Launch at Login, choose Clear All if you want to erase history, quit ClipShelf using Activity Monitor and move the installed app to the Trash.
