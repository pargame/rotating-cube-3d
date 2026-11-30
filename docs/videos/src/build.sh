#!/bin/sh
# coordinate-spaces-chain.mp4 재생성: Swift(CoreGraphics)로 프레임을 그리고 ffmpeg로 인코딩
set -e
FFMPEG=/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg
cd "$(dirname "$0")"
BIN="${TMPDIR:-/tmp}/coordinate_spaces"
swiftc -O coordinate_spaces.swift -o "$BIN"
"$BIN" render | "$FFMPEG" -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgba -s 1920x1080 -r 30 -i - \
  -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -movflags +faststart ../coordinate-spaces-chain.mp4
# 문서 임베드용 애니메이션 WebP (GitHub 문서에서 자동 재생)
"$FFMPEG" -hide_banner -loglevel error -y -i ../coordinate-spaces-chain.mp4 -vf "fps=15,scale=1280:-1:flags=lanczos" \
  -c:v libwebp_anim -quality 70 -compression_level 6 -loop 0 ../../images/04-coordinate-spaces-chain.webp
