#!/bin/sh
# Собирает приложение и установочный файл build/Sonora-Media-Player-<версия>.dmg.
set -eu
cd "$(dirname "$0")"
./build-app.sh
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
DMG="build/Sonora-Media-Player-$VERSION.dmg"
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/sonora-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
ditto "build/Sonora Media Player.app" "$STAGE/Sonora Media Player.app"
ln -s /Applications "$STAGE/Программы"
cat > "$STAGE/Как установить.txt" <<'T'
Как установить Sonora Media Player

1. Перетащите Sonora Media Player в папку «Программы».
2. Откройте Sonora Media Player из «Программ».

Если macOS не даёт открыть приложение
У этой версии пока нет платной подписи Apple, поэтому при первом запуске
система может показать предупреждение. Закройте его, откройте
«Системные настройки», раздел «Конфиденциальность и безопасность»,
внизу нажмите «Всё равно открыть». Это нужно один раз.

Нужен Mac с чипом Apple (M1 или новее) и macOS 12 или новее.
Больше ничего ставить не надо: всё для видео и музыки уже внутри.
T
hdiutil create -quiet -ov -volname "Sonora Media Player $VERSION" -srcfolder "$STAGE" \
    -fs HFS+ -format UDZO "$DMG"
echo "Готово: $DMG"
