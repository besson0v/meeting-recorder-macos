# Install Meeting Recorder 0.1.11

[Русский](INSTALL.md) · English

You need an Apple silicon Mac (M1 or later) running macOS 15 or newer. The disk image is about 550 MB. The app interface is in Russian. English is available as a transcription language.

1. Open the [0.1.11 release page](https://github.com/besson0v/meeting-recorder-macos/releases/tag/v0.1.11#english). Under **Assets**, download **Meeting-Recorder-0.1.11-macOS-arm64.dmg**.
2. Open the disk image, drag **Meeting Recorder** into **Applications**, and eject the disk image.
3. Open Meeting Recorder from Applications. Apple has not notarized this prerelease. If macOS blocks the app after the first launch attempt and you trust the source, go to **System Settings → Privacy & Security → Open Anyway**. [Apple's instructions](https://support.apple.com/en-us/102445)
4. When you first start a recording, grant access to the **microphone** and **screen and system audio recording**. If macOS asks you to reopen Meeting Recorder, do so before testing.
5. Record a short test. Speak into the microphone, play audio on your Mac, and stop recording. Open the meeting, play back the recording, and choose **Расшифровка → Действия → Запустить быструю** (Transcript → Actions → Start Fast). The app can notify you when the transcript is ready.

## Transcription models

- **Fast** uses the bundled Whisper Large v3 Turbo model and works offline immediately.
- **Detailed** uses Whisper Large v3. The first time you choose **Запустить подробную** (Start Detailed), the app offers to download the model. You can also install it in advance under **Настройки → Расшифровка** (Settings → Transcription). This is a one-time download of about 3.1 GB from Hugging Face. Keep the app open until the download and file verification finish. The detailed model then works offline. [Model file and checksum](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3.bin)

Choose a mode from the meeting's transcript actions. The default transcription language is Russian. To use English for a meeting, choose **Действия → Опции расшифровки · Язык → Английский**. Both models can mishear names, terms, and quiet speech.

## Storage and updates

The default meeting library is in **Documents → Meeting Recorder**. Audio, transcripts, and notes are stored separately from the app. The library remains when you remove or replace the app.

To choose a different location, open **Настройки → Хранение** (Settings → Storage). The app asks before copying the library and verifies the copy. If the selected folder becomes unavailable, new recordings go to the default location. You can move those recordings manually when the selected folder is available again.

Before upgrading, stop any active recording and quit the old version. Replace the app in Applications. If an earlier library is being migrated, wait for the copy to finish and check a few meetings before removing the old build.
