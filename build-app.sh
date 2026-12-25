#!/bin/sh
# Собирает «Sonora Media Player.app» в папке build. Запускать на Mac.
set -eu
cd "$(dirname "$0")"
[ -x vendor/ffmpeg/ffmpeg ] && [ -x vendor/ffmpeg/ffprobe ] || ./build-ffmpeg.sh
# имя пользователя этого Mac не должно попасть в готовый файл
RUSTFLAGS="--remap-path-prefix=$HOME=/build" cargo build --release
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
APP="build/Sonora Media Player.app"
TYPES=
for t in mp3 flac wav ogg m4a aac opus wma aif aiff ape mka ac3 dts mp4 m4v mov mkv webm avi wmv \
    flv mpg mpeg ts m2ts mts 3gp ogv vob m3u m3u8 pls; do
    TYPES="$TYPES<string>$t</string>"
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "assets/Sonora Theme.m4a" "$APP/Contents/Resources/"
cp assets/Sonora.icns "$APP/Contents/Resources/Sonora.icns"
cp vendor/ffmpeg/Licenses.txt "$APP/Contents/Resources/"
cp vendor/ffmpeg/ffmpeg vendor/ffmpeg/ffprobe "$APP/Contents/MacOS/"
cp target/release/sonora "$APP/Contents/MacOS/sonora"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Sonora Media Player</string>
  <key>CFBundleDisplayName</key><string>Sonora Media Player</string>
  <key>CFBundleIdentifier</key><string>local.sonora.player</string>
  <key>CFBundleExecutable</key><string>sonora</string>
  <key>CFBundleIconFile</key><string>Sonora</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Музыка и видео</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>CFBundleTypeExtensions</key><array>$TYPES</array>
  </dict></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP/Contents/MacOS/ffmpeg" "$APP/Contents/MacOS/ffprobe"
codesign --force --sign - "$APP"
echo "Готово: $APP"
