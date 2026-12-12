#!/bin/bash
# Rebuilds "Picull.app" in this folder. Run: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

# Kilter, the house font. A local copy lives in fonts/ (kept out of git, so the
# public repo doesn't redistribute it) and is refreshed from ~/Brand when that exists.
copy_kilter() {
    local brand="$HOME/Brand/Kilter/master/Kilter/OTF"
    mkdir -p fonts
    if [ -d "$brand" ]; then
        for f in Light Regular Medium Bold; do cp "$brand/Kilter-$f.otf" fonts/ 2>/dev/null || true; done
    fi
    if ls fonts/Kilter-*.otf >/dev/null 2>&1; then
        mkdir -p "$1/Contents/Resources/Fonts"
        cp fonts/Kilter-*.otf "$1/Contents/Resources/Fonts/"
    else
        echo "Note: Kilter not found; the app will use the system font."
    fi
}

APP="Picull.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

compile() {
    swiftc -O -swift-version 5 -parse-as-library "$@" \
        -target "$(uname -m)-apple-macos14.0" \
        Sources/*.swift -o "$APP/Contents/MacOS/Picull" 2>build.log
}

# The macOS 27 SDK needs a SwiftUI plugin that only comes with full Xcode.
# Without Xcode, fall back to the newest older SDK that is installed.
if ! compile; then
    built=""
    for sdk in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX2[0-6]*.sdk 2>/dev/null | sort -rV); do
        if compile -sdk "$sdk"; then built="$sdk"; break; fi
    done
    if [ -z "$built" ]; then
        grep "error:" build.log || cat build.log
        exit 1
    fi
fi
rm -f build.log

cp Info.plist "$APP/Contents/Info.plist"
copy_kilter "$APP"
# This folder syncs with iCloud, which adds file attributes that block signing.
# Clear them first. If signing still fails the app runs anyway (the compiler
# already signs the program inside it).
xattr -cr "$APP" 2>/dev/null || true
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "Note: could not re-sign the bundle; the app still runs."
echo "Built: $(pwd)/$APP"
