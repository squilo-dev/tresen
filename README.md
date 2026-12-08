# Tresen

A small menu bar tool for macOS 27. It hides menu bar icons behind macOS's own `«` and shows volume, brightness and power events in the notch.

![Volume, brightness and power in the notch](docs/notch.gif)

[Deutsch](README.de.md) · *Tresen* is German for bar counter.

## Features

- **Hide menu bar icons.** Everything left of the Tresen divider goes behind macOS's `«`. Click `«` and the icons appear right in the menu bar. After 10 seconds without the mouse in the menu bar they are hidden again.
- **Notch displays.** Volume, brightness, power connected or disconnected, battery full, battery low and Low Power Mode briefly open the notch, with a symbol on the left and a bar or short text on the right. Tresen replaces macOS's own volume and brightness banner.
- **Icon spacing.** Like Apple (16 pt), medium or tight, for the icons of other apps.
- Launch at login, English and German (follows the system language).
- No network access, no analytics. About 2,500 lines of Swift, built without Xcode.

## Requirements

- macOS 27 or later. Tested on 27.2.1.
- A Mac with Apple silicon. Tresen is made for MacBooks with a notch and hides icons only on the built-in display. On a display without a notch, all icons stay visible, and the notch displays appear at the top middle of the main display (untested).

## Install

### Download

1. Download `Tresen-x.y.z.zip` from [Releases](https://github.com/squilo-dev/tresen/releases/latest) and unzip it.
2. Move `Tresen.app` to your Applications folder.
3. Open it. The first time, macOS blocks it, because Tresen is not notarized (that needs a paid Apple developer account). Open System Settings → Privacy & Security, scroll down to the message about Tresen and click **Open Anyway**.
   If macOS says the app is damaged, run `xattr -dr com.apple.quarantine /Applications/Tresen.app` in Terminal and open it again.
4. Tresen shows a short guide and then asks for Accessibility access. That is needed for volume and brightness and for closing macOS's row next to the notch (see [Permissions](#permissions-and-privacy)).

After an update, Tresen asks for Accessibility once more: every version has a new signature, so the old permission no longer applies. If the volume keys still show macOS's banner, turn Tresen off and on again under System Settings → Privacy & Security → Accessibility.

### Build from source

```sh
xcode-select --install        # once, if the Command Line Tools are missing
git clone https://github.com/squilo-dev/tresen.git
cd tresen
./build.sh install            # builds and copies to ~/Applications/Tresen.app
open ~/Applications/Tresen.app
./build.sh test               # optional: runs the checks in tests/
./build.sh live               # optional: checks the running Tresen on the real menu bar
```

A self-built app needs no Gatekeeper step. Every build gets a new ad-hoc signature, so macOS asks for Accessibility again after each rebuild; `./build.sh install` removes the old entry for you.

## Usage

- **Show hidden icons:** click `«`.
- **Arrange icons:** while everything is shown, hold ⌘ and drag icons to the left (hidden) or right (visible) of the divider. New icons appear far left, so they start out hidden.
- **Menu:** click the divider. It has: hide icons now, auto-hide delay (5 seconds to never), icon spacing, notch displays (each can be turned off, plus a preview), launch at login, how it works, and quit. If the divider isn't right of the notch, "Hide Icons Now" tells you how to move it there.
- **Volume and brightness keys:** ⌥ + key opens System Settings as usual. ⌥⇧ + key changes in fine steps (1/64). With "Play feedback when volume is changed" turned on, Tresen plays the click like macOS; ⇧ + key turns it around for one press.

## Notch displays

![All notch displays](docs/notch-displays.png)

- Volume and mute, brightness: a bar that glides to the new value, also while you hold the key. Mute fades it out. At 0% or 100% it bounces gently past its end.
- Power connected (green bolt and charge) or disconnected (battery and charge).
- Battery full: “Charged”.
- Battery low: on battery, when the charge drops to 20% and to 10%, in red.
- Low Power Mode on or off.

A new event waits until the current one is done. Volume and brightness replace whatever is showing right away. With Reduce Motion turned on (System Settings → Accessibility → Display), nothing is animated.

Volume changes go through CoreAudio in 1/16 steps, like macOS. Brightness of the built-in display goes through DisplayServices, a private framework. Output devices without volume control (or without mute, for the mute key) stay with macOS. The brightness keys change the built-in display while the pointer is on it; with the pointer on another display they go to macOS.

## Permissions and privacy

- **Accessibility:** macOS 27 shows its own volume and brightness banner at the top right. So that it doesn't appear next to the notch display, Tresen catches the volume and brightness keys with an event tap and sets the values itself. The tap listens only to system-defined events (the media keys), not to normal typing. Tresen also uses Accessibility to read whether macOS's row left of the notch is open and to close it when hiding (see [How it works](#how-it-works)). Without Accessibility, everything else works: volume and brightness show macOS's banner, and after a click on `«` you may have to close macOS's row yourself. You can allow it later from the menu (Notch Displays). With both volume and brightness displays turned off, Tresen removes the tap. Tresen is signed with the hardened runtime, so other programs can't load code into it to borrow the permission.
- **Nothing leaves your Mac.** Tresen has no network code and collects nothing. Settings are stored in `~/Library/Preferences/local.tresen.plist`.
- **Icon spacing** is a global setting for all apps. Tresen only changes it when you pick a spacing in the menu.

## How it works

On macOS 27, `MenuBarAgent` manages the menu bar. Icons that don't fit right of the notch go behind its `«` (“Show hidden menu bar items”). Tresen uses that with a single icon of its own, a placeholder right next to the visible icons:

- **Hidden:** the placeholder is a little wider than the free space up to the notch. It no longer fits, so macOS puts it, and every icon left of it, behind `«`. The `«` then sits right next to the visible icons.
- **Click on `«`:** macOS opens its row, and the placeholder shows up in it. Tresen notices and shrinks to a thin divider. Now the hidden icons have room and slide into the menu bar. Icons that still don't fit stay in macOS's row left of the notch.
- **Auto-hide:** after the set time without the mouse in the menu bar (with no menu open and the mouse not in the popover of a menu bar icon), Tresen widens again. If the icons still fit after several tries, Tresen leaves them visible and tries once more later with the same width: after five minutes, then less and less often (at most once an hour), and after a display change or wake.
- **macOS's row:** when Tresen hides again, it closes macOS's row too, so the icons go behind `«` instead of into the row. Without Accessibility it can't; if the row is still open, Tresen shows everything and hides again after a menu, an app switch, or at the latest 15 seconds plus the set time. If macOS closes its row first (for example because a menu opened), Tresen hides as soon as no menu or popover is open and the mouse is out of the menu bar, without waiting for the set time.
- **Width limit:** macOS shows its row between the active app's name and the notch. If the hidden divider is wider than that space, macOS removes `«` altogether, and the hidden icons can't be reached. So the divider always stays narrower than that space. Tresen reads where the app's name ends through Accessibility, or estimates it from the name. When another app comes to the front and the divider is now too wide, Tresen measures again. If there isn't enough room while that app is in front, the icons stay visible until the next app comes to the front. Should `«` go missing anyway, Tresen shows all icons and tries again later.
- **Log:** Tresen writes each decision to the macOS log, a few lines per hide: `log show --last 1h --predicate 'subsystem == "local.tresen"'`. Errors it caught are marked as errors.

The old trick of blowing the divider up to 10,000 pt no longer works on macOS 27: macOS then puts only that one icon in the overflow and leaves the rest visible.

**Spacing:** Apps read the global values `NSStatusItemSpacing` and `NSStatusItemSelectionPadding` when they start (ByHost first, otherwise values written without `-currentHost`), and an icon is as wide as its image plus that value. Like Apple removes both values in both places (AppKit then uses 16), medium sets 8 and tight sets 3. An app picks up a change when it restarts, so logging out and back in is easiest. Apple's own icons (Wi-Fi, Bluetooth, battery, Control Center, clock) are laid out by MenuBarAgent with a fixed 16 pt gap that no setting changes.

## Settings

Besides the menu, a few values can be set with `defaults write local.tresen …`:

| Key | Default | Meaning |
| --- | --- | --- |
| `autoHideSeconds` | 10 | Seconds until icons are hidden again, 0 = never (also in the menu) |
| `overflowMargin` | 12 | How many points the placeholder is wider than the free space (0 to 200). If it still fits, Tresen adds 20 pt steps on its own. |

## Scripting

Tresen listens to the distributed notification `local.tresen.command`. The object is `show`, `hide`, `toggle`, `log` or `notch-demo` (all notch displays one after another); anything else is ignored. Any program can send these, so there is no command that changes a setting for good, and Tresen takes at most one command every half second. From Terminal:

```sh
echo 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("local.tresen.command"), object: "show", deliverImmediately: true)' | swift -
```

## Uninstall

1. Click the divider and turn off **Launch at Login**, then quit Tresen.
2. If you changed the icon spacing, pick **Like Apple** first, or run
   `defaults -currentHost delete -g NSStatusItemSpacing; defaults -currentHost delete -g NSStatusItemSelectionPadding`.
3. Delete `Tresen.app` and run `defaults delete local.tresen`.
4. Remove Tresen under System Settings → Privacy & Security → Accessibility, or run `tccutil reset Accessibility local.tresen`.

## Limitations

- Tested only on a MacBook Air with a notch, built-in display, macOS 27.2.1. External displays are untested; while the divider sits on a display without a notch, Tresen shows everything.
- When you click `«`, macOS's reveal animation is visible for a moment before the icons sit in the menu bar.
- If not all hidden icons fit right of the notch, the rest stays behind `«`.
- No “always hidden” section and no search.
- Brightness uses a private framework, which a macOS update could break.
- Not notarized (see [Install](#install)).

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/Hider.swift` | Every decision about showing and hiding, without system access |
| `Sources/LiveBar.swift` | What the menu bar shows right now, for `Hider` |
| `Sources/MacOSRow.swift` | Reads and closes macOS's row through Accessibility |
| `Sources/main.swift` | Feeds events to `Hider` and carries out its decisions; menu, spacing |
| `Sources/NotchHUD.swift` | Notch window, springs and drawing |
| `Sources/SystemEvents.swift` | Media keys, volume, brightness, power and battery events |
| `Sources/Rules.swift` | Decisions without system access, so the tests can check them |
| `Sources/Text.swift` | German and English texts |
| `icon/make_icon.swift` | Draws the app icon (command in `build.sh`) |
| `tools/docs/main.swift` | Renders the images in `docs/` from the app's own drawing code |
| `tests/main.swift` | Checks for steps, battery rules, bounce, media keys, hiding rules and the display queue (`./build.sh test`) |
| `tests/Sim.swift` | A model of macOS's menu bar for the hiding checks |
| `tools/live/main.swift` | Checks the running Tresen on the real menu bar (`./build.sh live`) |
| `docs/macos-menu-bar.md` | The menu bar behaviors Tresen relies on, as measured |

Comments in the code are in German.

## How hiding is tested

- **Against a model of macOS:** `tests/Sim.swift` rebuilds the menu bar as measured (see [docs/macos-menu-bar.md](docs/macos-menu-bar.md)), including the moment in which macOS has applied a new width but not yet arranged the bar. `./build.sh test` runs fixed scenarios against it, one for every hiding bug fixed so far, and 300 random sequences of clicks, menus, app switches, display changes, commands and pauses. After every step it checks rules from the user's point of view: hidden icons stay reachable, no wide divider is left on screen, nothing flickers, icons are hidden when nobody uses the menu bar, and Tresen only gives up when hiding really can't work. A failing sequence prints its seed, so it can be replayed: `TRESEN_SEED=<seed> TRESEN_RUNS=1 build/tests`. More sequences: `TRESEN_RUNS=20000 build/tests`.
- **On the real menu bar:** `./build.sh live` checks the running Tresen. It hides, clicks `«`, waits for auto-hide, closes macOS's row, puts an app with a long name in front, sends commands in quick succession and checks the log. It needs Accessibility for Terminal and doesn't move the mouse.

## License

[MIT](LICENSE). Tresen is not affiliated with Apple.
