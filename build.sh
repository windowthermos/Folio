#!/bin/bash
# Builds Folio.app and installs it in your Applications folder (~/Applications).
# Run:  bash build.sh
set -euo pipefail
cd "$(dirname "$0")"
APP="Folio.app"
OUT="$HOME/Library/Caches/Folio-build"      # build files stay off the drive
DEST="$HOME/Applications"

say() { printf "\n\033[1m%s\033[0m\n" "$1"; }

# 1. Checks
OSV="$(sw_vers -productVersion)"
if [ "${OSV%%.*}" -lt 14 ]; then echo "Folio needs macOS 14 or later (this Mac has $OSV)."; exit 1; fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are missing."
  echo "Run:  xcode-select --install   — then run this script again."
  exit 1
fi
ARCH="$(uname -m)"
mkdir -p "$OUT"
LOG="$OUT/build-log.txt"

# 2. Compile
say "Compiling Folio for $ARCH (macOS $OSV)…"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
if ! xcrun swiftc -O -swift-version 5 -parse-as-library -sdk "$SDK" -target "$ARCH-apple-macos14.0" \
      -o "$OUT/Folio" Sources/*.swift > "$LOG" 2>&1; then
  cat "$LOG"
  cp "$LOG" "./build-log.txt" 2>/dev/null || true
  echo
  echo "Build failed. The log is saved next to this script as build-log.txt — send it to Claude."
  exit 1
fi
grep -i "warning" "$LOG" | head -5 || true

# 3. Bundle
say "Making the app bundle…"
rm -rf "${OUT:?}/${APP:?}"
mkdir -p "$OUT/$APP/Contents/MacOS" "$OUT/$APP/Contents/Resources"
cp "$OUT/Folio" "$OUT/$APP/Contents/MacOS/Folio"
cp Info.plist "$OUT/$APP/Contents/Info.plist"
printf "APPL????" > "$OUT/$APP/Contents/PkgInfo"
ICONSET="$OUT/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$OUT/$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$OUT/$APP"
codesign --verify "$OUT/$APP"

# 4. Install
say "Installing to ${DEST}…"
pkill -x Folio 2>/dev/null && sleep 1 || true
mkdir -p "$DEST"
rm -rf "${DEST:?}/${APP:?}"
cp -R "$OUT/$APP" "$DEST/"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/$APP" >/dev/null 2>&1 || true

# 5. Dock (asks first)
if ! defaults read com.apple.dock persistent-apps 2>/dev/null | grep -q "Folio.app"; then
  read -r -p "Add Folio to your Dock? [Y/n] " ans || ans="y"
  if [[ ! "$ans" =~ ^[Nn] ]]; then
    defaults write com.apple.dock persistent-apps -array-add \
      "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>file://$DEST/$APP/</string><key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>"
    killall Dock
  fi
fi

say "Done: $DEST/$APP"
open "$DEST/$APP"
