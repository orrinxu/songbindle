#!/bin/bash
# Builds Songbindle.app: the SwiftUI interface plus the Go engine
# (cmd/songbindle-core) inside Contents/MacOS. Needs Go and the Xcode Command
# Line Tools (full Xcode is not required). Output: mac/build/Songbindle.app
#
#   mac/build.sh            # this Mac's architecture, release build
#   mac/build.sh universal  # Apple silicon and Intel in one app
set -euo pipefail
cd "$(dirname "$0")"
MAC=$(pwd)
REPO=$(cd .. && pwd)
OUT="$MAC/build"
APP="$OUT/Songbindle.app"
MODE=${1:-native}
VERSION=$(sed -n 's/^const Version = "\(.*\)"/\1/p' "$REPO/app/ui/ui.go")

command -v go >/dev/null || { echo "Go is not installed (https://go.dev/dl/)"; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/tmp"

echo "Building the engine (Go)…"
if [ "$MODE" = universal ]; then
  (cd "$REPO" && GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$OUT/tmp/core-arm64" ./cmd/songbindle-core)
  (cd "$REPO" && GOOS=darwin GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$OUT/tmp/core-amd64" ./cmd/songbindle-core)
  lipo -create -output "$APP/Contents/MacOS/songbindle-core" "$OUT/tmp/core-arm64" "$OUT/tmp/core-amd64"
  SWIFT_ARCH=(--arch arm64 --arch x86_64)
else
  (cd "$REPO" && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$APP/Contents/MacOS/songbindle-core" ./cmd/songbindle-core)
  SWIFT_ARCH=()
fi

echo "Building the interface (Swift)…"
swift build -c release ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"}
BIN=$(swift build -c release ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"} --show-bin-path)
cp "$BIN/Songbindle" "$APP/Contents/MacOS/Songbindle"

echo "Making the icon…"
ICONSET="$OUT/tmp/Songbindle.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
SRC="$REPO/app/build/appicon.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Songbindle.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Songbindle</string>
  <key>CFBundleDisplayName</key><string>Songbindle</string>
  <key>CFBundleIdentifier</key><string>io.github.songbindle</string>
  <key>CFBundleExecutable</key><string>Songbindle</string>
  <key>CFBundleIconFile</key><string>Songbindle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT licence. Not affiliated with Sony.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Songbindle reads and writes music and playlists on your Walkman.</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST

echo "Signing (ad hoc)…"
codesign --force --sign - "$APP/Contents/MacOS/songbindle-core"
codesign --force --sign - "$APP"
rm -rf "$OUT/tmp"
echo "Done: $APP"
