#!/bin/zsh
# Builds Tresen.app without Xcode (Command Line Tools are enough).
#
#   ./build.sh           build build/Tresen.app
#   ./build.sh install   build and copy to ~/Applications/Tresen.app (quits a running copy)
#   ./build.sh zip       build and pack build/Tresen-<version>.zip for a release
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
swiftc -O -target arm64-apple-macos14.0 Sources/*.swift -o "$APP/Contents/MacOS/Tresen"
# Ad-hoc signature: no Apple Developer account needed. macOS asks for Accessibility
# again after every new build, because the signature changes.
codesign --force --sign - "$APP"
echo "built: $APP ($VERSION)"

case "${1:-}" in
  install)
    pkill -x Tresen 2>/dev/null || true
    rm -rf ~/Applications/Tresen.app
    mkdir -p ~/Applications
    cp -R "$APP" ~/Applications/Tresen.app
    touch ~/Applications/Tresen.app
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Tresen.app
    echo "installed: ~/Applications/Tresen.app"
    ;;
  zip)
    ditto -c -k --keepParent "$APP" "build/Tresen-$VERSION.zip"
    shasum -a 256 "build/Tresen-$VERSION.zip"
    ;;
esac
