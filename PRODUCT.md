# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Stack

Delegated: a native macOS application built with SwiftUI and Apple system frameworks, with `whisper.cpp` embedded for offline transcription. The initial target is Apple silicon, specifically a MacBook Pro with M1 Pro and 16 GB RAM.

## Users

The primary user is Misha, who records online work meetings, mostly in Russian with occasional English and SAP terminology. A small private beta for friends may follow after the personal build is stable.

## Product Purpose

Record both the user's microphone and meeting audio without adding a bot to the call, then transcribe locally after recording. Keep a searchable local journal of meetings and export a structured Markdown transcript that can be sent to an external model for memo generation.

## Positioning

The product is a private, local-first meeting recorder: capture and transcription stay on the Mac, recording is initiated from one menu-bar icon, and the workflow produces portable Markdown rather than locking meetings into a cloud service.

## Operating Context

- The user may wear headphones; system audio must still be captured.
- Transcription starts after recording and may continue in the background for 15–30 minutes.
- Meetings are mostly Russian and can include English SAP vocabulary.
- The menu-bar control is used frequently; the journal window is opened to find, rename, categorize, tag, export, or add a memo.

## Capabilities and Constraints

- One menu-bar icon with a compact recording popover.
- Manual start and stop; no live transcript required.
- Capture microphone plus system audio without meeting bots.
- Offline transcription through `whisper.cpp`.
- Speakers are represented generically as “Я” and “Собеседник”; reliable name identification is out of scope for the first version.
- Meeting names default to date and time and can be renamed manually.
- Search is lexical in the first version; semantic search is deferred.
- Categories and hashtag-style tags support filtering.
- Audio is retained for 30 days; transcript and memo remain until manual deletion.
- Memo generation remains external initially; the app provides an “Добавить мемо” action for pasting the result back into the meeting.
- Data is local only; OneDrive/cloud synchronization is deferred.
- Transcription progress and completion notification are required.
- Export format is structured Markdown containing metadata, transcript, and optional memo.

## Evidence on Hand

- Detailed product specification: `TZ-local-meeting-recorder.md`.
- No existing visual identity, production UI, logo, or user recordings are committed to the project.

## Product Principles

1. Recording must be obvious, dependable, and recoverable.
2. Local privacy is the default, not an advanced setting.
3. Frequent actions stay compact; deeper organization lives in the journal window.
4. Status language says what is happening and what the user should do next.
5. Exported files remain useful outside the application.

## Accessibility & Inclusion

Use native macOS controls, keyboard navigation, VoiceOver labels, reduced-motion behavior, and do not rely on color alone for recording or processing states.
