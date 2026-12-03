#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h}"
OUTPUT_DIR="$ROOT_DIR/dist"
APP_DIR="$OUTPUT_DIR/Meeting Recorder.app"

cd "$ROOT_DIR"
swift build -c release

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$ROOT_DIR/.build/release/MeetingRecorder" "$APP_DIR/Contents/MacOS/MeetingRecorder"
cp "$ROOT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/MeetingRecorder.icns" ]]; then
    cp "$ROOT_DIR/Resources/MeetingRecorder.icns" "$APP_DIR/Contents/Resources/MeetingRecorder.icns"
fi
if [[ -d "$ROOT_DIR/Runtime/Whisper" ]]; then
    cp -R "$ROOT_DIR/Runtime/Whisper" "$APP_DIR/Contents/Resources/Whisper"
fi
# Keep the designated requirement stable between local builds. Without an
# explicit requirement an ad-hoc signature is identified by its changing
# binary hash, so macOS asks for ScreenCapture permission after every rebuild.
codesign --force --deep --sign - \
    --requirements '=designated => identifier "com.mbessonov.meetingrecorder"' \
    "$APP_DIR"

ditto -c -k --keepParent "$APP_DIR" "$OUTPUT_DIR/Meeting-Recorder-0.1.1.zip"
echo "$APP_DIR"
