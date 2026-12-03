# Meeting Recorder Design System

## Direction

Native macOS field notes: a quiet, light-first working surface inspired by well-kept meeting notebooks, translated into standard macOS controls rather than literal paper. The interface should disappear during frequent actions and become precise when reviewing a meeting.

## Visual language

- Use system typography and SF Symbols throughout.
- Base surfaces use macOS semantic materials and colors so light/dark mode remain native.
- Recording red is reserved for an active recording and destructive actions.
- A muted indigo selection tint identifies the current meeting, categories, and tags.
- Hairline separators and whitespace establish hierarchy; avoid nested cards and decorative glass.
- Durations and timestamps use monospaced digits only where alignment helps scanning.

## Layout

- Menu-bar popover: one primary action, current elapsed time, input status, and links to the journal/settings.
- Journal: native three-column `NavigationSplitView` — filters, meeting list, detail.
- Detail leads with title and metadata, then transcript, memo, and export actions.
- Recording and transcription states must remain legible without color.

## Interaction

- Frequent menu-bar actions are immediate and do not animate.
- State changes use only restrained system transitions and respect Reduce Motion.
- Buttons use native hover, pressed, focus, disabled, and keyboard behavior.
- Empty, processing, permission-denied, and failure states explain both the issue and recovery.

## Accessibility

- Every icon-only control has a text label and VoiceOver description.
- Full keyboard navigation and visible focus are required.
- Status is communicated with icon, label, and color together.
