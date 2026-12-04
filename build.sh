#!/bin/zsh
# Build Velvet.app — a proper bundle so WebKit cookies/login persist.
set -e
cd "$(dirname "$0")"

swift build -c release

APP="dist/Velvet.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Velvet "$APP/Contents/MacOS/Velvet"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Single source of truth for the bundle metadata (and the version the
# release workflow gates on) lives in the repo-root Info.plist.
cp Info.plist "$APP/Contents/Info.plist"

codesign --force -s - "$APP" 2>/dev/null || true

echo ""
echo "✓ Built $APP"
echo "  Run it with:  open $APP"
