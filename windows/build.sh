#!/bin/sh
# Собирает Sonora для Windows в Linux: sh windows/build.sh x86_64|i686   ->   build/win-<процессор>
# Сначала нужен windows/build-ffmpeg.sh с тем же процессором.
set -eu
cd "$(dirname "$0")/.."
ARCH=$1
HOST=$ARCH-w64-mingw32
LIB=vendor/win-$ARCH
OUT=build/win-$ARCH
V=$(cat VERSION)
mkdir -p "$OUT/obj" vendor

# заголовок и загрузчик WebView2: последний выпуск, который понимает Windows 7
WV=vendor/webview2
if [ ! -d "$WV" ]; then
    curl -fsSL --retry 3 -o "$OUT/obj/wv.zip" https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.1518.46/microsoft.web.webview2.1.0.1518.46.nupkg
    echo "63020b2d569d09a2098ae1ca20dd4cc281885f794aa00fc8812c6ab52dd49618  $OUT/obj/wv.zip" | sha256sum -c - >/dev/null
    mkdir "$WV"
    unzip -q "$OUT/obj/wv.zip" -d "$WV"
    # в mingw этот заголовок назван строчными буквами
    echo '#include <eventtoken.h>' >"$WV/build/native/include/EventToken.h"
fi

FLAGS="-std=gnu++17 -O2 -Wall -Wno-unknown-pragmas -Wno-missing-field-initializers -Wno-unused-parameter -municode -DUNICODE -D_UNICODE -DNOMINMAX -D_WIN32_WINNT=0x0601 -DWINVER=0x0601 -D__STDC_FORMAT_MACROS -DVERSION=\"$V\" -I$LIB/include -isystem $WV/build/native/include"
FF="-L$LIB/lib -lavfilter -lavformat -lavcodec -lswscale -lswresample -lavutil -ldav1d -lz"
SYS="-ld2d1 -ldwrite -lwindowscodecs -ldwmapi -lwinmm -lwinhttp -lws2_32 -lsecur32 -lcrypt32 -lncrypt -lbcrypt -lole32 -loleaut32 -luuid -lshlwapi -lshell32 -lcomdlg32 -lgdi32 -luser32 -ladvapi32 -lstrmiids"
LINK="-static -static-libgcc -static-libstdc++ -Wl,--gc-sections -Wl,--dynamicbase -Wl,--nxcompat -Wl,--major-subsystem-version,6 -Wl,--minor-subsystem-version,1"

pids=
python3 windows/words.py "$OUT/obj/words"
"$HOST-gcc-posix" -O2 -ffunction-sections -ISources/CSonora/include -c Sources/CSonora/calm.c -o "$OUT/obj/calm.o"
for f in base sound deck paint view window stage web player ambient main; do
    "$HOST-g++-posix" $FLAGS -ffunction-sections -c "windows/src/$f.cpp" -o "$OUT/obj/$f.o" &
    pids="$pids $!"
done
bad=0
for p in $pids; do wait "$p" || bad=1; done
[ $bad = 0 ] || exit 1
COMMAS=$(echo "$V" | tr . ,),0
"$HOST-windres" -Iwindows "-I$OUT/obj/words" "-DVERSION_COMMAS=$COMMAS" "-DVERSION_TEXT=\\\"$V\\\"" windows/sonora.rc "$OUT/obj/rc.o"
cd "$OUT"
R=../..
"$HOST-g++-posix" -mwindows -municode obj/base.o obj/sound.o obj/deck.o obj/paint.o obj/view.o obj/window.o obj/stage.o obj/web.o obj/player.o obj/ambient.o obj/calm.o obj/main.o obj/rc.o -L$R/$LIB/lib ${FF#* } $SYS $LINK -s -o sonora.exe
"$HOST-g++-posix" $(echo "$FLAGS" | sed "s#-I$LIB#-I$R/$LIB#; s#-isystem $WV#-isystem $R/$WV#") $R/windows/tests/tests.cpp obj/base.o obj/sound.o obj/deck.o obj/paint.o obj/calm.o -L$R/$LIB/lib ${FF#* } $SYS $LINK -s -o tests.exe
"$HOST-g++-posix" $(echo "$FLAGS" | sed "s#-I$LIB#-I$R/$LIB#; s#-isystem $WV#-isystem $R/$WV#") $R/windows/tests/drive.cpp obj/paint.o obj/base.o obj/sound.o $SYS $LINK -s -o drive.exe
BITS=x64; [ "$ARCH" = i686 ] && BITS=x86
cp "$R/$WV/build/native/$BITS/WebView2Loader.dll" .
{ cat "$R/$LIB/Licenses.txt"; printf '\n===== WebView2 Loader =====\n\n'; cat "$R/$WV/LICENSE.txt"; printf '\n===== Sonora =====\n\n'; cat $R/LICENSE; printf '\n\n'; cat $R/Sounds/SOUNDS.txt; } >Licenses.txt

# ничего новее Windows 7
"$HOST-objdump" -p sonora.exe | grep -E "DLL Name|^\s+[0-9a-f]+\s+[0-9]+ " | awk '/DLL Name/{d=$3;next}{print d, $3}' | sort >imports.txt
if grep -iE "api-ms-win|ucrtbase|vcruntime|GetSystemTimePreciseAsFileTime|WaitOnAddress|WakeByAddress|GetDpiForWindow|SetThreadDescription|CreateFile2|PathCch|GetTempPath2|PackageFamily" imports.txt; then
    echo "Это есть не во всех Windows 7"; exit 1
fi
echo "Готово: $OUT/sonora.exe, библиотек: $(cut -d' ' -f1 imports.txt | sort -u | wc -l)"
