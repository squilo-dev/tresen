#!/bin/zsh
# Builds Tresen.app without Xcode (Command Line Tools are enough).
#
#   ./build.sh           build build/Tresen.app
#   ./build.sh install   build and copy to ~/Applications/Tresen.app (quits a running copy)
#   ./build.sh zip       build and pack build/Tresen-<version>.zip for a release
#   ./build.sh test      build and run the checks in tests/
#   ./build.sh live      check the running Tresen on the real menu bar (tools/live/main.swift)
set -euo pipefail
cd "${0:A:h}"

if ! command -v swiftc >/dev/null; then
  echo "swiftc not found. Install the Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

APP=build/Tresen.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
# Redraw the icon: swiftc -O icon/make_icon.swift -o build/make_icon && build/make_icon build/Tresen.iconset && iconutil -c icns build/Tresen.iconset -o icon/Tresen.icns
cp icon/Tresen.icns "$APP/Contents/Resources/Tresen.icns"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/*.swift -o "$APP/Contents/MacOS/Tresen"
# Ad-hoc signature: no Apple Developer account needed. macOS asks for Accessibility
# again after every new build, because the signature changes.
# Hardened runtime: no DYLD_INSERT_LIBRARIES, so no other code can borrow Tresen's
# Accessibility permission.
codesign --force --options runtime --sign - "$APP"
echo "built: $APP ($VERSION)"

case "${1:-}" in
  install)
    pkill -x Tresen 2>/dev/null || true
    # The old Accessibility entry belongs to the previous signature and no longer applies.
    # Removing it lets Tresen ask cleanly on the next launch.
    tccutil reset Accessibility local.tresen >/dev/null 2>&1 || true
    rm -rf ~/Applications/Tresen.app
    mkdir -p ~/Applications
    cp -R "$APP" ~/Applications/Tresen.app
    touch ~/Applications/Tresen.app
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Tresen.app
    echo "installed: ~/Applications/Tresen.app"
    ;;
  test)
    swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
      Sources/NotchHUD.swift Sources/SystemEvents.swift Sources/Rules.swift Sources/Hider.swift Sources/Text.swift \
      tests/Sim.swift tests/main.swift -o build/tests
    build/tests
    ;;
  live)
    swiftc -O -swift-version 5 -target arm64-apple-macos14.0 tools/live/main.swift -o build/live
    build/live
    ;;
  zip)
    # Ohne erweiterte Attribute und mit Zeiten in UTC.
    TZ=UTC ditto -c -k --norsrc --noextattr --keepParent "$APP" "build/Tresen-$VERSION.zip"
    shasum -a 256 "build/Tresen-$VERSION.zip"
    ;;
esac
