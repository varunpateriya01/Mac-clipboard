# ClipShelf troubleshooting

[Back to setup](README.md)

| Problem | What to try |
| --- | --- |
| Two clipboard icons | Use Activity Monitor to quit both ClipShelf processes. Open only the installed copy in Applications. Enable Launch at Login on that copy. |
| No Dock icon | This is expected. Look near the clock or press Option + Command + V. If neither works, open ClipShelf from Applications. |
| Shortcut doesn't work | Try the menu bar icon. Quit duplicate copies and check whether another app uses the same shortcut. Reopen ClipShelf after resolving the conflict. |
| History is empty | Check that monitoring is not **Paused**, clear the search field/filter pills, and copy fresh text. |
| Password wasn't saved | This is intentional: ClipShelf skips concealed/transient entries from password managers for your privacy. |
| Screenshot is missing | Hold Control with the screenshot shortcut (`⌃⇧⌘4`) to copy the image to the clipboard. Clear the search field. |
| History won't save | Check free disk space and access to the storage folder. If the index is damaged, **Clear** → **Clear All** resets it and deletes saved history. |
| Auto-paste doesn't paste | Grant Accessibility permission to ClipShelf in **System Settings → Privacy & Security → Accessibility**. If you rebuilt the app locally, remove (`-`) any old ClipShelf entry there and re-add `~/Applications/ClipShelf.app`. |
| Asked "Allow Until Tomorrow" daily | On newer macOS, open **System Settings → Privacy & Security → System & App Protection Override → ClipShelf** and change the app permission from temporary to permanent (or turn off **Paste directly on click** in ClipShelf settings). |
| Login toggle needs approval | Check Login Items in System Settings. Keep the app in its installed location. |

## Build or launch problems

- **Developer tools missing?** Run `xcode-select --install`, finish installation, then retry the command that failed.
- **Can’t find install.sh?** Open the extracted folder containing `Package.swift` and `build.sh`.
- **Mac blocks the downloaded app?** Build from trusted source on your Mac using the README commands.
- **Deleted text still pastes?** ClipShelf clears its own history. Copy harmless text to replace the Mac’s current clipboard.
- **Need the storage folder?** In Finder press Shift + Command + G and enter `~/Library/Application Support/ClipShelf/`. Avoid editing files while ClipShelf runs.

## Uninstall

Disable Launch at Login, choose **Clear** → **Clear All** if you want to erase history, quit ClipShelf using Activity Monitor, and move the installed app to the Trash.
