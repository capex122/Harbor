#!/bin/bash
# Test clips for the playback test: a moving pattern with a clock, a tone, two audio languages and subtitles.
set -euo pipefail
out=$1
mkdir -p "$out/hls"
cd "$out"
for i in $(seq 0 29); do
  printf '%d\n00:00:%02d,000 --> 00:00:%02d,900\nSubtitle line %d\n\n' $((i + 1)) $((i * 2)) $((i * 2 + 1)) $((i + 1))
done > subs.srt
video=(-f lavfi -i testsrc2=size=1280x720:rate=24:duration=60)
tone=(-f lavfi -i "sine=frequency=440:duration=60")
ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }
ff "${video[@]}" "${tone[@]}" -f lavfi -i "sine=frequency=880:duration=60" -i subs.srt \
  -map 0:v -map 1:a -map 2:a -map 3:s -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 48 -c:a aac -c:s srt \
  -metadata:s:a:0 language=eng -metadata:s:a:1 language=deu -metadata:s:s:0 language=eng h264.mkv
ff "${video[@]}" "${tone[@]}" -t 20 -c:v libx265 -preset ultrafast -x265-params log-level=error -tag:v hvc1 -pix_fmt yuv420p \
  -c:a aac -movflags +faststart hevc.mp4 &
ff "${video[@]}" "${tone[@]}" -t 20 -s 640x360 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -c:a libopus vp9.webm &
ff -i h264.mkv -map 0:v -map 0:a:0 -c copy -f hls -hls_time 4 -hls_playlist_type vod -hls_segment_filename 'hls/%03d.ts' hls/index.m3u8
ff -i h264.mkv -map 0:v -map 0:a:0 -c copy -f mpegts live.ts
wait
