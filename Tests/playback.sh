#!/bin/bash
# Exercise the real view hierarchy in an offscreen process using only generated media.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/media.XXXXXXXX")
trap 'if [[ "$scratch" == "$PWD"/.build/media.???????? ]]; then /usr/bin/find "$scratch" -depth -delete; fi' EXIT
python3 Scripts/prepare-agentsview.py "$scratch"
runtime="$HOME/Library/Application Support/PersonOS/Runtime"
mkdir -p "$scratch/home/Library/Application Support/PersonOS" "$scratch/Resources/Kristal"
ln -s "$runtime" "$scratch/home/Library/Application Support/PersonOS/Runtime"
cp Mac/Kristal/archive.py "$scratch/Resources/Kristal/"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export PERSONOS_HOME="$scratch/library" PERSONOS_MEDIA="$scratch/media" TZ=Asia/Shanghai
mkdir -p "$HOME" "$TMPDIR" "$PERSONOS_HOME/Attachments" "$PERSONOS_MEDIA"
ffmpeg -nostdin -v error -f lavfi -i 'color=blue:size=240x160:duration=2' \
    -an -metadata creation_time=2024-02-29T01:05:00Z -c:v libx264 -pix_fmt yuv420p "$PERSONOS_MEDIA/demo.mov"
ffmpeg -nostdin -v error -f lavfi -i 'color=orange:size=384x216' \
    -frames:v 1 -update 1 "$PERSONOS_MEDIA/still.png"
ffmpeg -nostdin -v error -f lavfi -i 'anullsrc=sample_rate=44100:channel_layout=mono' \
    -t 2 -c:a pcm_s16le "$PERSONOS_HOME/Attachments/silent.wav"

ffmpeg -nostdin -v error -i "$PERSONOS_HOME/Attachments/silent.wav" \
    -metadata creation_time=2024-02-29T01:05:00Z -c:a aac "$PERSONOS_MEDIA/demo.m4a"

python3 -IB Tests/compile-app.py "$scratch/Viewer" Tests/MediaWindow.swift
"$scratch/Viewer"
