#!/bin/bash
# Builds the app (menu bar app, opens its window on launch) into ./build.
# NAME is what the Mac shows (Finder, Dock, menus); keep it equal to Brand.name in BrandMark.swift.
# Settings live under the bundle id, so keep it the same between builds.
# To use your own bundle id or signing certificate, put BUNDLE_ID=... and/or IDENTITY=... in .build-local
# (not checked in), or set them in the environment.
NAME="b·organised"
EXE="borganised"   # the binary inside the bundle: plain ASCII
set -euo pipefail
cd "$(dirname "$0")"
[ -f .build-local ] && . ./.build-local
BUNDLE_ID="${BUNDLE_ID:-app.borganised}"
IDENTITY="${IDENTITY:-b-organised Local Signing}"
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
swift build -c release
APP="build/$NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Flow "$APP/Contents/MacOS/$EXE"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The B² bee for the sidebar footer, if it's there.
for f in Resources/*.png; do [ -e "$f" ] && cp "$f" "$APP/Contents/Resources/"; done
# The website blocker helper and its one-time installer (Settings → Blocked websites).
cp Resources/siteblock/*.sh "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSMicrophoneUsageDescription</key><string>$NAME listens while you dictate a task into quick capture.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>$NAME turns what you say into the text of a new task.</string>
</dict></plist>
PLIST
# Sign with the local signing certificate when it exists (make-signing-cert.sh creates it once),
# so macOS keeps microphone, speech and other permissions across rebuilds. Otherwise sign ad hoc.
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1 && codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "Signed with $IDENTITY"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "Signed ad hoc (run make-signing-cert.sh once to keep permissions across rebuilds)"
fi
echo "Built $APP"
