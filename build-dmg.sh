#!/bin/sh
# Собирает приложение и установочный файл build/Sonora-Media-Player-<версия>.dmg.
set -eu
cd "$(dirname "$0")"
./build-app.sh
VERSION=$(cat VERSION)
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

Нужен Mac с чипом Apple (M1 или новее) и macOS 13 или новее.
Больше ничего ставить не надо: всё для видео и музыки уже внутри.
T
hdiutil create -quiet -ov -volname "Sonora Media Player $VERSION" -srcfolder "$STAGE" \
    -fs HFS+ -format UDZO "$DMG"
# по этому файлу приложение узнаёт о новой версии
python3 - "$VERSION" "$DMG" > build/latest.json <<'P'
import hashlib, json, os, re, sys
version, dmg = sys.argv[1:]
notes = re.search(r"^## " + re.escape(version) + r"\b[^\n]*\n(.*?)(?=^## |\Z)", open("CHANGELOG.md", encoding="utf-8").read(), re.S | re.M)
name = os.path.basename(dmg)
print(json.dumps({"tag_name": "v" + version, "body": notes.group(1).strip() if notes else "", "assets": [{
    "name": name, "size": os.path.getsize(dmg),
    "browser_download_url": f"https://github.com/shukuroffalisher-star/sonora-media-player/releases/download/v{version}/{name}",
    "digest": "sha256:" + hashlib.sha256(open(dmg, "rb").read()).hexdigest()}]}, ensure_ascii=False, indent=1))
P
echo "Готово: $DMG и build/latest.json"
