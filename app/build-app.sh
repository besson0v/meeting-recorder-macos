#!/bin/zsh
set -euo pipefail

root="${0:A:h}"
runtime="${MEETING_RECORDER_RUNTIME:-$root/Runtime}"
output="${1:-$root/dist}"
app="$output/Meeting Recorder.app"

if [[ "$(uname -m)" != arm64 ]]; then
    print -u2 'Сборка поддерживает Mac с Apple silicon.'
    exit 1
fi
if [[ -e "$app" || -L "$app" ]]; then
    print -u2 "Укажите новый каталог сборки. Приложение уже существует: $app"
    exit 1
fi

required=(
    Whisper/whisper-cli
    Whisper/whisper-vad-speech-segments
    Whisper/ggml-large-v3-turbo-q5_0.bin
    Whisper/ggml-silero-v6.2.0.bin
    Whisper/LICENSE-Whisper-CPP
    Whisper/LICENSE-Whisper-Models
    Whisper/LICENSE-Silero-VAD
    LocalVQE/liblocalvqe.0.dylib
    LocalVQE/localvqe-v1.4-aec-200K-f32.gguf
    LocalVQE/LICENSE
    LocalVQE/LICENSE-ggml
)
for file in "${required[@]}"; do
    [[ -f "$runtime/$file" ]] || { print -u2 "Отсутствует $runtime/$file"; exit 1; }
done

swift build --package-path "$root" -c release -Xswiftc -gnone
mkdir -p "$output"
stage="$(mktemp -d "$output/.build-app.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/Meeting Recorder.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources/Whisper" "$resources/LocalVQE"
cp -X "$root/.build/release/MeetingRecorder" "$bundle/Contents/MacOS/"
cp -X "$root/Info.plist" "$bundle/Contents/"
for file in "${required[@]}"; do
    cp -X "$runtime/$file" "$resources/$file"
done
cp -X "$root/Resources/MeetingRecorder.icns" "$resources/"
cp -PX "$runtime/Whisper/"*.dylib "$resources/Whisper/"

identifier="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$root/Info.plist")"
codesign --force --deep --sign - \
    --requirements "=designated => identifier \"$identifier\"" "$bundle"
codesign --verify --deep --strict "$bundle"
mv -n "$bundle" "$app"
[[ ! -d "$bundle" ]] || { print -u2 "Каталог приложения уже существует: $app"; exit 1; }
print "$app"
