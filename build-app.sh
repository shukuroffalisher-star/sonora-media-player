#!/bin/sh
# Собирает «Sonora Media Player.app» в папке build. Запускать на Mac.
set -eu
cd "$(dirname "$0")"
[ -f vendor/ffmpeg/lib/libavcodec.a ] || ./build-ffmpeg.sh
# имя пользователя этого Mac не должно попасть в готовый файл
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$PWD=/build" -Xcc "-ffile-prefix-map=$PWD=/build"
VERSION=$(cat VERSION)
APP="build/Sonora Media Player.app"
TYPES=
for t in mp3 flac wav ogg oga m4a m4b aac opus wma aif aiff ape wv mka ac3 dts mp4 m4v mov mkv webm avi wmv \
    flv mpg mpeg ts m2ts mts 3gp ogv vob m3u m3u8 pls; do
    TYPES="$TYPES<string>$t</string>"
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "assets/Sonora Theme.m4a" assets/Sonora.icns vendor/ffmpeg/Licenses.txt CHANGELOG.md "$APP/Contents/Resources/"
cp -R Languages "$APP/Contents/Resources/Languages"
mkdir -p "$APP/Contents/Resources/Sounds"
cp Sounds/*.m4a "$APP/Contents/Resources/Sounds/"
printf '\n\n' >> "$APP/Contents/Resources/Licenses.txt"
cat Sounds/SOUNDS.txt >> "$APP/Contents/Resources/Licenses.txt"
LANGS="<string>ru</string>"
for f in Languages/*.json; do
    [ -f "$f" ] || continue
    l=$(basename "$f" .json)
    [ "$l" != zh ] || l=zh-Hans
    LANGS="$LANGS<string>$l</string>"
done
cp "$(swift build -c release --show-bin-path)/Sonora" "$APP/Contents/MacOS/sonora"
strip -S -x "$APP/Contents/MacOS/sonora"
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
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>CFBundleLocalizations</key><array>$LANGS</array>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Музыка и видео</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>CFBundleTypeExtensions</key><array>$TYPES</array>
  </dict></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Готово: $APP"
