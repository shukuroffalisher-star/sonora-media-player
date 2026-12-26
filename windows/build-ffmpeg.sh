#!/bin/sh
# Собирает библиотеки ffmpeg для Windows. Запускается в Linux, нужны mingw-w64, nasm, meson, ninja, zlib.
# sh windows/build-ffmpeg.sh x86_64|i686   ->   vendor/win-<процессор>
# Без частей под GPL: лицензия LGPL 2.1.
set -eu
cd "$(dirname "$0")/.."
ARCH=$1
OUT="$PWD/vendor/win-$ARCH"
HOST=$ARCH-w64-mingw32
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fetch() { # адрес, контрольная сумма, папка
    curl -fsSL --retry 3 -o "$WORK/$3.archive" "$1"
    echo "$2  $WORK/$3.archive" | sha256sum -c - >/dev/null
    mkdir "$WORK/$3"
    tar -xf "$WORK/$3.archive" -C "$WORK/$3" --strip-components 1
}
fetch https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz \
    1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 ffmpeg
fetch https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2 \
    afc5378daba30eafd11d7b4f0ec863270d7b175f38393a2e1e0ff76f3a45c8b9 dav1d

FAMILY=$ARCH; [ "$ARCH" = i686 ] && FAMILY=x86
cat >"$WORK/cross" <<T
[binaries]
c = '$HOST-gcc'
ar = '$HOST-ar'
strip = '$HOST-strip'
windres = '$HOST-windres'
[built-in options]
c_args = ['-D_WIN32_WINNT=0x0601']
[host_machine]
system = 'windows'
cpu_family = '$FAMILY'
cpu = '$ARCH'
endian = 'little'
T
meson setup "$WORK/dav1d/out" "$WORK/dav1d" --cross-file "$WORK/cross" --prefix "$WORK/libs" --libdir lib \
    --buildtype release --default-library static -Denable_tools=false -Denable_tests=false >"$WORK/log" 2>&1 &&
    ninja -C "$WORK/dav1d/out" install >>"$WORK/log" 2>&1 || { tail -40 "$WORK/log"; exit 1; }

cd "$WORK/ffmpeg"
# Windows 7 сама предлагает только TLS 1.0, а сайтам нужен 1.2: просим его явно
sed -i 's/schannel_cred.dwFlags |= SCH_CRED_NO_DEFAULT_CREDS;/&\n        if ((GetVersion() \& 0xff) == 6) schannel_cred.grbitEnabledProtocols = 0xA80;/' libavformat/tls_schannel.c
grep -q 0xA80 libavformat/tls_schannel.c
{
    PKG_CONFIG_LIBDIR="$WORK/libs/lib/pkgconfig" ./configure \
        --arch="$ARCH" --target-os=mingw32 --cross-prefix="$HOST-" --enable-cross-compile \
        --pkg-config=pkg-config --pkg-config-flags=--static --disable-autodetect \
        --extra-cflags="-D_WIN32_WINNT=0x0601 -DWINVER=0x0601" \
        --prefix="$WORK/ready" --disable-doc --disable-debug --disable-programs --disable-avdevice \
        --enable-w32threads --enable-libdav1d --enable-zlib --enable-schannel --enable-dxva2 --enable-d3d11va \
        --disable-encoders --disable-muxers \
        --disable-protocols --enable-protocol=file,data,crypto,tcp,udp,rtp,tls,http,https,httpproxy,rtmp,rtmps,hls \
        --disable-filters --enable-filter=bwdif,format,scale,null,atempo,aformat,aresample,anull &&
        make -j"$(nproc)" install
} >"$WORK/log" 2>&1 || { tail -40 "$WORK/log"; tail -30 ffbuild/config.log; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/lib"
cp "$WORK/ready/lib/"*.a "$WORK/libs/lib/libdav1d.a" "$OUT/lib/"
cp -R "$WORK/ready/include" "$OUT/include"
"$HOST-strip" -g "$OUT/lib/"*.a
{
    echo "Sonora использует FFmpeg 9.1 (LGPL 2.1 или новее), dav1d 1.5.5 (BSD 2-Clause), zlib и WebView2 Loader (BSD 3-Clause)."
    echo "Исходный код: https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz"
    echo "и https://code.videolan.org/videolan/dav1d/-/archive/1.5.5/dav1d-1.5.5.tar.bz2"
    echo "В FFmpeg изменена одна строка, она видна в windows/build-ffmpeg.sh."
    echo "Код Sonora открыт. Чтобы заменить FFmpeg своей сборкой, поменяйте этот файл"
    echo "и соберите приложение заново: https://github.com/shukuroffalisher-star/sonora-media-player"
    printf '\n===== FFmpeg =====\n\n'
    cat COPYING.LGPLv2.1
    printf '\n===== dav1d =====\n\n'
    cat "$WORK/dav1d/COPYING"
} >"$OUT/Licenses.txt"
echo "Готово: $OUT"
