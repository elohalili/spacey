# SpaceKeeper

Menu bar app that remembers which **display + Space + frame** every window lives on and puts them back after a reboot. Works with SIP enabled.

## How it works
- **Snapshot** every 30 s, on Space change, on sleep and on shutdown → `~/Library/Application Support/SpaceKeeper/snapshots/`.
  Windows on all Spaces are found via the Accessibility API (plus the remote-token trick for windows on hidden Spaces); Space membership via read-only SkyLight calls.
- **After login** (uptime < 15 min) it waits for apps to reopen their windows, then restores the latest snapshot taken *before* boot.
- **Moving a window to another Space** without SIP changes: it holds the window's frame with a synthetic mouse-down and presses your "Move left/right a space" shortcut; the window travels along. You'll see Spaces flash for a few seconds. Details in [Moving windows between Spaces](#moving-windows-between-spaces).
- Windows are matched by app + title + size + position. Off-screen windows are always pulled back onto a screen.

## Moving windows between Spaces
macOS has no public API for this. The private SkyLight calls only work from the Dock process, which requires disabling SIP (that's what yabai does). SpaceKeeper simulates what a person does instead: hold the window, switch Space, let go.

Tested on macOS 26.7. What matters:
- **Grab point:** the empty frame area around the close/minimize/zoom buttons (between them, then above, left, below). This is window frame in every app, including Chrome, Spotify, Slack, WhatsApp and Electron apps. Points elsewhere in the title bar often land on tabs or buttons.
- **Verified grab:** each candidate point gets a 30 px test drag, measured with window-server bounds. The first point that moves the window is kept held.
- **Focus and hover first:** Chrome/Spotify only start a drag in their focused window (`AXMain`/`AXFocused`), after the cursor has hovered in like a real hand.
- **Mouse-down with click count 1** (`mouseEventClickState`), otherwise even Finder ignores it.
- **No leftover modifiers:** mouse events clear all flags, and a `flagsChanged` reset follows each ⌃←/→. Otherwise Control stays attached and the click becomes Ctrl-click = right click.
- **Attempts ≥ 0.8 s apart:** quicker attempts count as a double-click, which on Chrome's tab strip opens a new tab.
- **Your shortcuts:** the Space shortcuts are read from `com.apple.symbolichotkeys` (IDs 79/81), so custom shortcuts work.
- **Ruled out:** dragging thumbnails in Mission Control (ignores synthetic drags) and events sent straight to the app process (`postToPid`).

## Requirements
- System Settings → Keyboard → Keyboard Shortcuts → Mission Control: **Move left a space / Move right a space** enabled (default ⌃← / ⌃→).
- System Settings → Desktop & Dock: "Automatically rearrange Spaces based on most recent use" **off**; "Displays have separate Spaces" on.
- Accessibility permission for SpaceKeeper.

## Build / install
```sh
scripts/build-app.sh --install   # builds, copies to /Applications (or ~/Applications), launches
```
Then grant Accessibility and enable **Launch at login** from the menu.

Ad-hoc signed builds lose the Accessibility grant on each rebuild. To avoid that, create a self-signed code-signing certificate named `SpaceKeeper Local` in Keychain Access (Certificate Assistant → Create a Certificate → type *Code Signing*); the build script uses it automatically.

## CLI (for debugging)
```sh
.build/release/SpaceKeeper dump     # displays and Spaces
.build/release/SpaceKeeper scan     # every window and its Space
.build/release/SpaceKeeper save     # manual snapshot
.build/release/SpaceKeeper restore  # restore latest snapshot
.build/release/SpaceKeeper rescue   # pull off-screen windows back
```
Log: `~/Library/Logs/SpaceKeeper.log`.

## Limits
- Windows in fullscreen Spaces, minimized, or on "All Desktops" are skipped.
- Missing Spaces are not created; windows go to the last Space on that display (logged).
- Apps that don't reopen their windows at login can't be restored.
