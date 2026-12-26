#!/bin/sh
# Образцы для проверок: заставка Sonora и движущаяся картинка, никаких чужих записей.
set -eu
OUT=$1
mkdir -p "$OUT"
T="assets/Sonora Theme.m4a"
f() { ffmpeg -nostdin -loglevel error -y "$@"; }
V="-f lavfi -i testsrc2=s=1920x1080:r=60:d=10"
S="-f lavfi -i testsrc2=s=640x360:r=30:d=8"
cp "$T" "$OUT/тема.m4a"
printf '1\r\n00:00:01,000 --> 00:00:03,000\r\nПривет\r\n<i>мир</i>\r\n\r\n2\r\n00:00:04,000 --> 00:00:06,000\r\nВторая строка\r\n' >"$OUT/u.srt"
iconv -f utf-8 -t cp1251 "$OUT/u.srt" >"$OUT/h264.srt"
f $V -i "$T" -t 10 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac "$OUT/h264.mp4" &
f $S -i "$T" -i "$T" -i "$OUT/u.srt" -t 8 -map 0:v -map 1:a -map 2:a -map 3:s -c:v libx265 -preset ultrafast -x265-params log-level=none -c:a aac -c:s srt -metadata:s:a:0 language=rus -metadata:s:a:1 language=eng "$OUT/hevc.mkv" &
f $S -i "$T" -t 8 -c:v libaom-av1 -cpu-used 8 -row-mt 1 -b:v 500k -c:a libopus "$OUT/av1.mkv" &
f $S -i "$T" -t 8 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -c:a libopus "$OUT/vp9.webm" &
f $S -i "$T" -t 8 -c:v mpeg4 -c:a libmp3lame "$OUT/mpeg4.avi" &
f -i "$T" -t 8 "$OUT/tone.mp3" & f -i "$T" -t 8 "$OUT/tone.flac" & f -i "$T" -t 8 -c:a libopus "$OUT/tone.opus" & f -i "$T" -t 8 "$OUT/tone.wma" &
wait
rm "$OUT/u.srt"
head -c 50000 /dev/urandom >"$OUT/broken.mp4"
ls -la "$OUT"
