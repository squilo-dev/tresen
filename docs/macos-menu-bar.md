# How macOS 27's menu bar behaves

Tresen only works because macOS behaves in certain ways. This page lists every such behavior Tresen relies on, measured on a 13-inch MacBook with a notch running macOS 27.2. Each one is built into the model in `tests/Sim.swift`, which the checks in `./build.sh test` run against. `./build.sh live` checks the most important ones on the real menu bar.

If a macOS update changes one of these, change the model first. The checks then show what in Tresen no longer fits.

| # | Behavior | Where Tresen relies on it | Checked live |
| --- | --- | --- | --- |
| 1 | Status items right of the notch are laid out from right to left. The first item that no longer fits, and every item left of it, goes behind `«`. | The whole hiding trick | yes |
| 2 | An item is as wide as its length plus 16 pt. A variable-length item with the 6 pt divider image is 22 pt wide. | Measuring the free space | |
| 3 | When an item's length changes, macOS first applies the new width at the old position (the item sticks out to the right) and arranges the bar a moment later. Measuring in between gives nearly the whole space right of the notch. | `Hider`: never measure while hiding, and wait until the divider is no longer stuck at its old left edge | yes (commands in quick succession) |
| 4 | Items behind `«` are parked under the notch and are not visible. They don't appear in the Accessibility tree. | Telling hidden from shown: only a divider in the row counts as a click on `«`, one under the notch counts as hidden | yes |
| 5 | `«` is a button of `com.apple.MenuBarAgent` under `AXExtrasMenuBar`, with the identifier `menu-bar-overflow-indicator` (closed) or `menu-bar-overflow-indicator-expanded` (open). `AXPress` opens and closes the row. | `MacOSRow` | yes |
| 6 | A click on `«` opens a row left of the notch, between the active app's menus and the notch. The hidden items keep their order in it. | Noticing a reveal | yes |
| 7 | macOS closes its row when a menu opens, or when the user clicks elsewhere. It does not close it when an item's length changes. | Following the row, closing it before hiding | yes |
| 8 | If an item behind `«` is longer than the row can show, macOS removes `«` altogether. The limit is the space left of the notch, minus where the active app's name ends, minus 44 pt. Measured: an app whose name ends at 98 pt, 500 pt fine, 505 pt gone. Finder (105 pt) 470 fine, 500 gone. System Settings (200 pt) 400 fine, 440 gone. | `Rules.maxHiddenLength`, and showing everything when `«` is missing | yes (an app with a long name in front) |
| 9 | The app menu (the app's name in bold) is the second item of the app's `AXMenuBar`, and its frame ends where the row may begin (Finder: 105 pt). The name starts at 43 pt and is followed by 21 to 23 pt of space, measured on 17 apps. The menu bar belongs to `NSWorkspace.menuBarOwningApplication`, which isn't always the frontmost app. | `LiveBar.appNameEnd`: read through Accessibility, otherwise estimated from the name | |
| 10 | Window lists (`CGWindowListCopyWindowInfo`) don't contain status items on macOS 27, only the menu bar itself. Positions come from the item's own window or from Accessibility. | `LiveBar`, `tools/live` | |
| 11 | On a display without a notch there is nothing to overflow into at the notch. Not measured yet, so the model assumes the harder case: with separate Spaces, the active menu bar, and with it the divider, moves to the display the user clicks on without a display change notification. | Showing everything off the notch | |
| 12 | Apple's own items (Wi-Fi, battery, clock and so on) are laid out by MenuBarAgent with a fixed 16 pt gap. | Icon spacing | |
| 13 | AppKit reports a new position and a new visibility of the divider's window separately, in either order. On hiding, the window turns invisible while still at its old position; on showing, it first gets the narrow width under the notch and then moves. MenuBarAgent's Accessibility tree follows on its own schedule. | `Hider` decides from where the divider is, not from the order of notifications | yes |
| 14 | While the microphone, camera or screen recording is in use, the Window Server shows its dot in a 28 × 28 pt window named `StatusIndicator` at the top right corner, at a level far above the menu bar. Measured with the microphone in use; camera and screen recording presumably show the same window. | `Rules.menuBarPanels`: windows of the Window Server are not popovers | |
| 15 | When a display is added (an iPad via Sidecar, a monitor, a virtual display), AppKit moves every window of the app that lies entirely within the menu bar strip: a visible one right away, a hidden one the next time it is ordered in. `constrainFrameRect` is not asked. Moving a display in the arrangement doesn't do this, and a window reaching below the strip stays put. Measured: always to y = 92, just above the Dock, whatever the size of the new display. | `NotchHUD.keepInPlace`: the notch display's window is put back after every show, every move Tresen didn't make and every display change, without assuming where AppKit put it | yes (adds an empty virtual display for a few seconds) |

## Assumed, not observed

The model also contains a few things that haven't been seen on the real menu bar but would be plausible. Tresen has to cope with them anyway:

- MenuBarAgent doesn't answer for up to a second, or briefly returns its items without `«`. Tresen counts `«` as missing only if every read for 1.5 seconds says so, and a read that gets no answer doesn't count.
- AppKit briefly reports the parked divider as visible.
- With separate Spaces, the menu bar moves to another display without a display change notification (see 11).

## Re-measuring

- 1, 3 to 8: `./build.sh live`.
- 8: hide with a fixed length and watch whether `«` stays. Both Tresen's log and the Accessibility tree of MenuBarAgent show it. Do this with apps whose names end at different places in front.
- 9: compare the frame of the second item in the frontmost app's `AXMenuBar` with the width of its name.
- 13: Tresen's log shows the frame and visibility it saw with every decision.
- 15: `./build.sh live` adds an empty virtual display and checks where the next notch display appears. Tresen's log says when it put the window back (`notch` category).
