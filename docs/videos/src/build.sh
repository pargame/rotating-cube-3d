#!/bin/sh
# coordinate-spaces-chain.mp4 재생성: Swift(CoreGraphics)로 프레임을 그리고 ffmpeg로 인코딩
set -e
cd "$(dirname "$0")"
BIN="${TMPDIR:-/tmp}/coordinate_spaces"
swiftc -O coordinate_spaces.swift -o "$BIN"
"$BIN" render | ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgba -s 1920x1080 -r 30 -i - \
  -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -movflags +faststart ../coordinate-spaces-chain.mp4
