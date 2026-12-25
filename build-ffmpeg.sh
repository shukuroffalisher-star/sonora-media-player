#!/bin/sh
# Собирает ffmpeg и ffprobe для Sonora в папку vendor/ffmpeg.
# Читает файлы и ссылки, сам ничего не раздаёт, без частей под GPL: лицензия LGPL 2.1.
# Нужны инструменты командной строки Apple и python3.
set -eu
cd "$(dirname "$0")"
OUT="$PWD/vendor/ffmpeg"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/sonora-ffmpeg.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export MACOSX_DEPLOYMENT_TARGET=12.0
JOBS=$(sysctl -n hw.ncpu)

fetch() { # адрес, контрольная сумма, папка
    curl -fsSL --retry 3 -o "$WORK/$3.archive" "$1"
    echo "$2  $WORK/$3.archive" | shasum -a 256 -c - >/dev/null
    mkdir "$WORK/$3"
    tar -xf "$WORK/$3.archive" -C "$WORK/$3" --strip-components 1
}
fetch https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz \
    1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 ffmpeg &
A=$!
fetch https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2 \
    afc5378daba30eafd11d7b4f0ec863270d7b175f38393a2e1e0ff76f3a45c8b9 dav1d &
B=$!
python3 -m venv "$WORK/py"
"$WORK/py/bin/pip" install -q --disable-pip-version-check meson ninja
wait $A
wait $B
echo "Исходники скачаны, суммы совпали"

# dav1d раскодирует AV1 там, где этого не умеет видеочип
export PATH="$WORK/py/bin:$PATH"
meson setup "$WORK/dav1d/out" "$WORK/dav1d" --prefix "$WORK/libs" --libdir lib \
    --buildtype release --default-library static \
    -Denable_tools=false -Denable_tests=false >"$WORK/log" 2>&1 &&
    ninja -C "$WORK/dav1d/out" install >>"$WORK/log" 2>&1 || { tail -30 "$WORK/log"; exit 1; }

# libxml2 есть в macOS, но без описания для pkg-config; нужен для потоков DASH
SDK=$(xcrun --show-sdk-path)
cat >"$WORK/libs/lib/pkgconfig/libxml-2.0.pc" <<PC
Name: libxml2
Description: libxml2
Version: 2.9.13
Libs: -lxml2
Cflags: -I$SDK/usr/include/libxml2
PC

cd "$WORK/ffmpeg"
{
    PKG_CONFIG_LIBDIR="$WORK/libs/lib/pkgconfig" ./configure \
        --cc=clang --pkg-config-flags=--static --extra-libs=-liconv --disable-autodetect \
        --disable-doc --disable-debug --disable-ffplay \
        --enable-libdav1d --enable-videotoolbox --enable-zlib --enable-bzlib --enable-iconv \
        --enable-securetransport --enable-libxml2 \
        --disable-encoders --enable-encoder=pcm_f32le,rawvideo,subrip,srt,png,wrapped_avframe \
        --disable-muxers --enable-muxer=pcm_f32le,rawvideo,srt,image2,null \
        --disable-protocols --enable-protocol=file,pipe,data,crypto,tcp,udp,rtp,tls,http,https,httpproxy,rtmp,rtmps \
        --disable-indevs --enable-indev=lavfi --disable-outdevs \
        --disable-filters \
        --enable-filter=scale,scale_vt,hwdownload,hwupload,format,null,fps,trim,setpts,transpose,hflip,vflip,rotate,crop,bwdif,aresample,atempo,aformat,anull,apad,atrim,asetpts,anullsrc &&
        make -j"$JOBS" ffmpeg ffprobe
} >"$WORK/log" 2>&1 || { tail -30 "$WORK/log"; exit 1; }

mkdir -p "$OUT"
cp ffmpeg ffprobe "$OUT/"
strip "$OUT/ffmpeg" "$OUT/ffprobe"
{
    echo "Sonora использует FFmpeg 9.1 (LGPL 2.1 или новее) и dav1d 1.5.5 (BSD 2-Clause)."
    echo "Исходный код: https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz"
    echo "и https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2"
    echo "Сборка описана в build-ffmpeg.sh. FFmpeg лежит отдельными программами"
    echo "в Contents/MacOS, их можно заменить своей сборкой."
    printf '\n===== FFmpeg =====\n\n'
    cat COPYING.LGPLv2.1
    printf '\n===== dav1d =====\n\n'
    cat "$WORK/dav1d/COPYING"
} >"$OUT/Licenses.txt"
echo "Готово: $OUT"
