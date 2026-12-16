# SpaceKeeper

Menu bar app that remembers which **display + Space + frame** every window lives on and puts them back after a reboot. Works with SIP enabled.

## How it works
- **Snapshot** with *Save layout now* (default) → `~/Library/Application Support/SpaceKeeper/snapshots/`. Optional *Auto-save* toggle: every 30 s, on Space change, sleep and shutdown.
  Windows on all Spaces are found via the Accessibility API (plus the remote-token trick for windows on hidden Spaces); Space membership via read-only SkyLight calls.
- **After login** (uptime < 15 min) it waits for apps to reopen their windows, then restores the latest snapshot taken *before* boot.
- **Moving a window to another Space** without SIP changes: it holds the window's frame with a synthetic mouse-down and presses your "Move left/right a space" shortcut; the window travels along. You'll see Spaces flash for a few seconds. Details in [Moving windows between Spaces](#moving-windows-between-spaces).
- **Other display:** the held window is dragged across to the target display, then carried to its Space. Moving it there through Accessibility is unreliable, and Chrome ignores it.
- Windows are matched by app + title + size + position. Off-screen windows are always pulled back onto a screen.

## Move planner
Restores are planned, not done window by window (`Planner.swift`). Costs: a **Space step** (~0.55 s, the slow part), a **drag** between the two displays' visible Spaces (~0.5 s, no step), and a **carry** (hold a window while a display switches, so it rides along at the cost of a drag).
- At every view it delivers each window whose source and target are both visible.
- When a display switches to Space X, one window headed for X rides along.
- Windows that must change Space on the *same* display are **parked** on the other display's visible Space and dragged back once their Space is shown.
- Depth-first search over view sequences with branch-and-bound + memoization picks the cheapest plan (a few ms), ending on the Spaces you were viewing.
- **Fast paths:** a cross-display move first tries AX repositioning (~0.1 s, works for Chrome, Teams, Docker…), and the result is remembered per app. The mouse is used only for apps that refuse it and for holding a window during a Space switch. The grab point that worked last time is reused per app without the test wiggle; a failed drop triggers re-learning. Space switches use ⌃1…⌃N "Switch to Desktop" jumps when enabled (one animation whatever the distance).
- **Settings:** *End on saved Spaces* (menu) can be turned off to skip the final switches. Turn on System Settings → Accessibility → Display → **Reduce motion** for faster Space animations.
- After every action it replans from the live state (failed grabs, windows that moved, max 3 tries per window). Step/drag costs are learned from real restores.

`SpaceKeeper plan` prints the plan for the current layout without moving anything.

## Performance
Measured on macOS 26.7 (laptop + 1 external display, 2 + 3 Spaces), alternating between two saved layouts. Time from pressing Restore to done, 0 failures in every run:

| Version | Layout A (8 windows) | Layout B (8–10 windows) |
|---|---|---|
| One by one, original timing | — | 43.4 s |
| One by one, pauses ÷3 | 18.8 s | 21.3 s |
| Planner (mouse drags) | 12.9 s | 13.8 s |
| Planner + AX moves + ⌃N jumps + remembered grabs | **3.7 s** | **4.7 s** |

About 9× faster than the first version. The start countdown also went from 2 s to 0.5 s. What's left is mostly the 3–4 Space animations (Reduce motion shortens them).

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
.build/release/SpaceKeeper plan     # dry run: print the move plan
.build/release/SpaceKeeper restore  # restore latest snapshot
.build/release/SpaceKeeper rescue   # pull off-screen windows back
.build/release/SpaceKeeper xdisp <wid>  # move one window to the other display (AX or drag)
```
Log: `~/Library/Logs/SpaceKeeper.log`.

## Limits
- Windows in fullscreen Spaces, minimized, or on "All Desktops" are skipped.
- Missing Spaces are not created; windows go to the last Space on that display (logged).
- Apps that don't reopen their windows at login can't be restored.
