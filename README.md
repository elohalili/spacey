<div align="center">

<img src="docs/hero.svg" alt="Spacey: Because Apple Wouldn't!" width="100%">

<br>

<a href="#how-to-install"><img src="https://img.shields.io/badge/macOS-13%2B-B48CFF?style=for-the-badge&logo=apple&logoColor=white&labelColor=2B1D63" alt="macOS 13+"></a>
<img src="https://img.shields.io/badge/Swift-native-7FD3FF?style=for-the-badge&logo=swift&logoColor=white&labelColor=2B1D63" alt="Swift">
<img src="https://img.shields.io/badge/SIP-stays%20on-7CFFC4?style=for-the-badge&labelColor=2B1D63" alt="SIP stays on">
<img src="https://img.shields.io/badge/restore-~4%20s-FFC46B?style=for-the-badge&labelColor=2B1D63" alt="Restore in about 4 s">
<a href="https://github.com/elohalili/spacey/stargazers"><img src="https://img.shields.io/github/stars/elohalili/spacey?style=for-the-badge&logo=github&color=D9CCFF&labelColor=2B1D63" alt="Stars"></a>

### Are you also tired of your Mac rearranging the damn windows and Spaces?

Fear no more, we have the Solution!<br>
**Spacey, 'cause Apple wouldn't!**

Place your windows and Spaces, hit **Save** and you're done.<br>
Placement is fucked? Press **Restore** and voilà! 🪐

<sub>So many years and Apple couldn't fix this, so we had to enslave AI to make it for us.<br>
If it works like shit, blame it on AI, not on me!<br>
And if you think you could do better, make your own. Just give me a ⭐ and fucking fork it.</sub>

<br>

[**Install**](#how-to-install) · [**How it works**](#how-does-it-work-you-dont-care-but-here) · [**Benchmarks**](#is-it-fast-bragging-section) · [**Dark magic**](#moving-windows-between-spaces-aka-the-dark-magic) · [**CLI**](#cli-for-when-it-breaks-and-it-will)

</div>

<img src="docs/divider.svg" alt="" width="100%">

## What does it do?
Menu bar app. Remembers which **display + Space + frame** every window lives on and shoves them back after a reboot. Works with SIP enabled, because no, you shouldn't have to disable SIP to keep your windows where you left them.

## How does it work? (you don't care, but here)
- **Snapshot** with *Save layout now* (default) → `~/Library/Application Support/Spacey/snapshots/`. Optional *Auto-save* toggle: every 30 s, on Space change, sleep and shutdown.
  Windows on all Spaces are found via the Accessibility API (plus the remote-token trick for windows on hidden Spaces); Space membership via read-only SkyLight calls.
- **After login** (uptime < 15 min) it waits for apps to reopen their windows, then restores the latest snapshot taken *before* boot.
- **Moving a window to another Space** without SIP changes: it holds the window's frame with a synthetic mouse-down and presses your "Move left/right a space" shortcut; the window travels along. Yes, Spaces will flash for a few seconds. Deal with it. Details in [Moving windows between Spaces](#moving-windows-between-spaces-aka-the-dark-magic).
- **Other display:** first it just asks the app to move the window over through Accessibility (fast, works for most apps). Apps that refuse get the held window dragged across by hand, then carried to its Space.
- Windows are matched by app + title + size + position. Off-screen windows are always pulled back onto a screen, including "ghost" windows whose frame sits on one display while macOS keeps them on a Space of the other (drawn nowhere, and clicks at their position hit some other window).

## Move planner (yes, it has a planner, we're fancy)
Restores are planned, not done window by window (`Planner.swift`). Costs: a **Space step** (~0.55 s, the slow part), a **drag** between the two displays' visible Spaces (~0.5 s, no step), and a **carry** (hold a window while a display switches, so it rides along at the cost of a drag).
- At every view it delivers each window whose source and target are both visible.
- When a display switches to Space X, one window headed for X rides along.
- Windows that must change Space on the *same* display are **parked** on the other display's visible Space and dragged back once their Space is shown.
- Depth-first search over view sequences with branch-and-bound + memoization picks the cheapest plan (a few ms), ending on the Spaces you were viewing.
- **Fast paths:** a cross-display move first tries AX repositioning (~0.1 s, works for Chrome, Teams, Docker…), and the result is remembered per app (it takes 2 misses in a row to give up on an app, so one hiccup doesn't stick). The mouse is used only for apps that refuse it and for holding a window during a Space switch. The grab point that worked last time is reused per app without the test wiggle; a failed drop triggers re-learning. Space switches use ⌃1…⌃N "Switch to Desktop" jumps when enabled (one animation whatever the distance).
- **Settings:** *End on saved Spaces* (menu) can be turned off to skip the final switches. Turn on System Settings → Accessibility → Display → **Reduce motion** for faster Space animations.
- After every action it replans from the live state (failed grabs, windows that moved, max 3 tries per window). Step/drag costs are learned from real restores.

`Spacey plan` prints the plan for the current layout without moving anything.

## Is it fast? (bragging section)
Measured on macOS 26.7 (laptop + 1 external display, 2 + 3 Spaces), alternating between two saved layouts. Time from pressing Restore to done, 0 failures in every run:

| Version | Layout A (8 windows) | Layout B (8–10 windows) |
|---|---|---|
| One by one, original timing | — | 43.4 s |
| One by one, pauses ÷3 | 18.8 s | 21.3 s |
| Planner (mouse drags) | 12.9 s | 13.8 s |
| Planner + AX moves + ⌃N jumps + remembered grabs | **3.7 s** | **4.7 s** |

About 9× faster than the first version. The start countdown also went from 2 s to 0.5 s. What's left is mostly the 3–4 Space animations, and those are Apple's fault (Reduce motion shortens them).

## Moving windows between Spaces (aka the dark magic)
macOS has no public API for this. Shocking, I know. The private SkyLight calls only work from the Dock process, which requires disabling SIP (that's what yabai does). Spacey does what a sad human does instead: hold the window, switch Space, let go.

Tested on macOS 26.7. What matters:
- **Grab point:** the empty frame area around the close/minimize/zoom buttons (between them, then above, left, below). This is window frame in every app, including Chrome, Spotify, Slack, WhatsApp and Electron apps. Points elsewhere in the title bar often land on tabs or buttons.
- **Verified grab:** each candidate point gets a 30 px test drag, measured with window-server bounds. The first point that moves the window is kept held.
- **Focus and hover first:** Chrome/Spotify only start a drag in their focused window (`AXMain`/`AXFocused`), after the cursor has hovered in like a real hand.
- **Mouse-down with click count 1** (`mouseEventClickState`), otherwise even Finder ignores it.
- **No leftover modifiers:** mouse events clear all flags, and a `flagsChanged` reset follows each ⌃←/→. Otherwise Control stays attached and the click becomes Ctrl-click = right click.
- **Attempts ≥ 0.8 s apart:** quicker attempts count as a double-click, which on Chrome's tab strip opens a new tab.
- **Your shortcuts:** the Space shortcuts are read from `com.apple.symbolichotkeys` (IDs 79/81), so custom shortcuts work.
- **Ruled out:** dragging thumbnails in Mission Control (ignores synthetic drags) and events sent straight to the app process (`postToPid`).

## Requirements (read them, or don't come crying)
- System Settings → Keyboard → Keyboard Shortcuts → Mission Control: **Move left a space / Move right a space** enabled (default ⌃← / ⌃→).
- System Settings → Desktop & Dock: "Automatically rearrange Spaces based on most recent use" **off** (seriously, who turned that on by default?); "Displays have separate Spaces" on.
- Accessibility permission for Spacey. Without it, restores refuse to run (otherwise every move fails and Spacey would learn garbage about your apps).

## How to install?
Ask your AI instead of wasting your time.

Still here? Fine:
```sh
scripts/build-app.sh --install   # builds, copies to /Applications (or ~/Applications), launches
```
Then grant Accessibility and enable **Launch at login** from the menu.

Ad-hoc signed builds lose the Accessibility grant on every rebuild (thanks again, Apple). To avoid that, create a self-signed code-signing certificate named `Spacey Local` in Keychain Access (Certificate Assistant → Create a Certificate → type *Code Signing*); the build script uses it automatically.

## CLI (for when it breaks, and it will)
```sh
.build/release/Spacey dump     # displays and Spaces
.build/release/Spacey scan     # every window and its Space
.build/release/Spacey save     # manual snapshot
.build/release/Spacey plan     # dry run: print the move plan
.build/release/Spacey restore  # restore latest snapshot
.build/release/Spacey rescue   # pull off-screen and ghost windows back
.build/release/Spacey grabinfo [wid…]  # read-only: what sits under each grab point (no clicks)
.build/release/Spacey xdisp <wid>  # move one window to the other display (AX or drag)
.build/release/Spacey demo     # play the working/done animations and sounds (moves nothing)
```
Log: `~/Library/Logs/Spacey.log`. Paste it to your AI, not to me.

## Limits (aka stuff it won't do, don't ask)
- Windows in fullscreen Spaces, minimized, or on "All Desktops" are skipped.
- Missing Spaces are not created; windows go to the last Space on that display (logged).
- Apps that don't reopen their windows at login can't be restored. Blame the app.

## Contributing
Think you can do better? Prove it. ⭐ it, fork it, PR it.

<img src="docs/divider.svg" alt="" width="100%">

<div align="center">
<img src="docs/footer.svg" alt="Made with spite. Built by AI. Blame accordingly." width="100%">
</div>
