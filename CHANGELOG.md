# Changelog

## 1.5.1 (2026-12-06)

Fixes from a review of the whole code for edge cases.

- Security: the app is signed with the hardened runtime. Before, another program could load its own code into Tresen and use its Accessibility permission.
- Security: the `login` scripting command is gone. Any program could send it and turn on launch at login without asking.
- Notch displays no longer get lost when a key press falls into the short pause between two displays.
- The bounce at 0% and 100% no longer builds up while you hold a key.
- The notch closes and brightness fades even while a Tresen dialog is open.
- After an update, Tresen asks for Accessibility again, because the new version has a new signature and the old permission no longer applies.
- If Accessibility is turned off later, Tresen gives the keys back to macOS right away. With volume and brightness displays both off, it doesn't watch the keys at all.
- Mute key on devices without mute, and brightness keys with the pointer on an external display, go to macOS.
- Holding the mute key no longer flips mute on and off.
- Volume feedback sound like macOS, when "Play feedback when volume is changed" is on. ⇧ turns it around for one press.
- "Charged" shows once per plug-in, even with a charge limit.
- "Hide Icons Now" explains what to do when the divider isn't right of the notch (common after the first install).
- Hiding stops retrying after a while if the icons still fit, instead of trying every second.
- Notch position and hiding are measured correctly when the built-in display isn't the leftmost screen.
- No crash when no screen is connected (closed lid at a dock while a display is unplugged).
- Only one copy of Tresen runs; the newest one wins.
- Icon spacing is no longer set again at every launch.
- Launch at Login: if macOS waits for approval, the menu opens Login Items in System Settings.
- The debug log can't crash the app on a full disk and stays below 2 MB.
- `./build.sh test` runs checks for steps, battery rules, bounce and the display queue, also in CI.

## 1.5.0 (2026-12-06)

First public release.

- English interface. Tresen follows the system language: German if German is preferred, English otherwise.
- Icon spacing: Tresen no longer touches the global spacing values unless you pick a spacing in the menu.
- First launch: the guide comes first, then the Accessibility request (before, both appeared at once).
- The bounce at 0% and 100% is slower and calmer and no longer builds up while you hold a key.
- Requires macOS 27.

## 1.4.1

- The notch keeps its round corners while closing; the last points fade out instead of flashing a square shape.

## 1.4.0

- The bar glides to the new value, also on the first key press. Mute fades it, and it bounces at 0% and 100%.
- Symbols are drawn at their natural size: the speaker is the same size at every level, only the waves change.
- Reduce Motion turns animations off.

## 1.3.0

- Notch displays for volume, brightness, power, battery full, battery low and Low Power Mode.
- Tresen takes over the volume and brightness keys so macOS's own banner doesn't show as well.

## 1.2.0

- Default icon spacing is Like Apple (16 pt).

## 1.1.0

- App icon.

## 1.0.0

- Hides menu bar icons behind macOS 27's `«` with a single placeholder item.
