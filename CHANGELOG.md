# Changelog

## 1.5.4 (2026-12-08)

Fixes a case where `«` disappeared and the hidden icons could no longer be reached.

- If hiding ran twice in quick succession, as can happen after a display change, Tresen measured the divider while it was still moving and made it far too wide. macOS then removed `«`, and with it the way to the hidden icons and the divider. Hiding while already hidden now does nothing.
- The hidden divider is never wider than what macOS's row can show. macOS shows that row between the active app's name and the notch, and removes `«` when the divider doesn't fit there.
- If `«` is missing anyway, for example while an app with a very long name is in front, Tresen shows all icons and tries again later. This uses Accessibility.
- 115 checks.

## 1.5.3 (2026-12-08)

Fixes for showing hidden icons with `«` when not all of them fit right of the notch.

- After a click on `«`, auto-hide left the icons in macOS's row left of the notch, on top of the app menus, until you clicked the arrows yourself. Tresen now closes macOS's row when it hides, so the icons go behind `«` again. This uses Accessibility; without it, nothing changes.
- When macOS closes its row by itself (for example because a menu opened), Tresen now hides the right side too, as soon as no menu or popover is open and the mouse is out of the menu bar. Before, it waited for the full Auto-Hide time.
- 112 checks.

## 1.5.2 (2026-12-07)

Fixes for hiding, the notch displays, scripting and the build.

- On a display without a notch (lid closed at a monitor, or the divider on an external display), Tresen no longer tries to hide icons. Before, it could leave an empty gap or keep flickering. All icons stay visible there, and hiding resumes once the divider is back next to the notch, also with Auto-Hide set to Never, including when Tresen starts on such a display.
- Auto-hide waits while the mouse is in the popover of a menu bar icon, so the icon doesn't move away under it.
- With Auto-Hide on, if hiding gives up because the icons keep fitting, Tresen tries once more later with the same width: after five minutes, then less and less often, and after a display change or wake. Before, auto-hide stayed off until a restart.
- Copies started at the same moment no longer quit each other, exactly one stays. The newest copy also wins when started directly from Terminal instead of the Finder. An older copy that doesn't quit within three seconds is ended.
- "Like Apple" icon spacing also clears values that other tools left behind, including ones written without `-currentHost`. While such a value applies, the menu no longer ticks Like Apple. If the spacing can't be saved, Tresen says so.
- A volume reading that isn't a valid number no longer turns into full volume. If the volume can't be read (for example while the output device changes), the keys go to macOS. If the device refuses a change, the notch shows the real level.
- Holding and releasing a media key go the same way as pressing it, to Tresen or to macOS, even if ⌥ changes in between.
- If the media keys can't be taken over although Accessibility is allowed, the Notch Displays menu says so.
- `overflowMargin` only applies from 0 to 200 pt; other values can no longer break the divider.
- Scripting: only `show`, `hide`, `toggle`, `log` and `notch-demo` do something, at most one every half second. Before, any other object toggled hiding. Commands also arrive after Tresen has shown a dialog, even when sent without `deliverImmediately`.
- Setting the clock back no longer blocks scripting commands or the « reveal: Tresen measures short waits by the time since startup.
- The debug log goes to the macOS log instead of a file.
- English menu titles and dialogs follow the macOS style; the German Auto-Hide items start with a capital letter.
- README images without mock menu titles, which the open notch cut off. The battery rows say "at 20%", matching when the warning appears.
- Fewer wake-ups: the timers let macOS group them, without a notch display Tresen doesn't scan the window list, and if auto-hide can't hide right now it waits for the next interval instead of retrying every second.
- Build: the GitHub workflow runs with read-only permissions and fixed action versions and doesn't keep its token on disk. The release zip no longer contains extended file attributes.
- 103 checks instead of 19: mute and 0 %, "Charged" after replugging, media keys (also with ⌥ changing while a key is held), hiding rules, scripting commands, start order of copies.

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
