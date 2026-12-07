# Meeting Recorder for macOS

[Русский](README.md) · English

Meeting Recorder captures microphone and system audio on separate tracks. Transcription starts on demand and runs locally. Use the meeting library to play recordings, edit transcripts, keep meeting notes, and search past meetings.

**0.1.10 · prerelease · Apple silicon · macOS 15+**

[Download the disk image](https://github.com/besson0v/meeting-recorder-macos/releases/download/v0.1.10/Meeting-Recorder-0.1.10-macOS-arm64.dmg) · [Installation guide](docs/INSTALL.en.md) · [Release notes in English](https://github.com/besson0v/meeting-recorder-macos/releases/tag/v0.1.10#english)

## Features

- Record, pause, and resume both tracks on a shared timeline. The app preserves the original audio and applies echo cancellation when preparing audio for transcription.
- Choose fast or detailed transcription, queue jobs, edit timestamped transcripts, and copy or export the selected version. The default transcription language is Russian and can be changed per meeting.
- Search the meeting library, including transcripts and notes. Filter by date, add tags and nested categories, and rename meetings.
- Edit meeting notes with formatting, tables, inline images, and attachments. Export notes to PDF.
- Import and export audio. Adjust the system audio level separately during playback.
- Choose where to store meetings and remove old audio while keeping transcripts and notes.

The app interface is in Russian. It supports English and other transcription languages.

## Privacy

Recordings, transcripts, and notes are stored on your Mac. An internet connection is needed to download the app and, optionally, install the detailed model. Recording and transcription work locally. You decide whether to share exported transcripts with another service to generate meeting notes.

## Build from source

Use an Apple silicon Mac running macOS 15 or later with Xcode and Swift 6. The release bundles the audio libraries and the fast model. To build locally, point the build script to the `Contents/Resources` folder from the same release. To find it in Finder, right-click the application and choose **Show Package Contents**.

```bash
MEETING_RECORDER_RUNTIME="/Applications/Meeting Recorder.app/Contents/Resources" ./app/build-app.sh
```

The application appears at `app/dist/Meeting Recorder.app`. To choose another output directory, pass it as the first argument. The detailed model can be installed from the app. [Dependency sources and licenses](docs/RUNTIME.md)
