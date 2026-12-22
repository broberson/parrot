# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Customizable global shortcuts in Settings for reading/stopping, pause/resume, stop while speaking, skip, faster and slower. Defaults keep the existing shortcuts and choices are saved across restarts.

### Fixed

- Shortcuts can be modifier-only combinations such as Fn+Command: hold the modifiers and release them to record; they watch modifier events instead of using Carbon hotkeys.
- Speed is limited to the voice engine's 0.5×–2.0× range; a higher saved speed (for example 2.25×) made every read fail with a synthesis error and reset to idle.
- Audio no longer silently fails with the UI stuck on "speaking": stream and synthesis errors reset playback state, the output stream is reused while healthy and reopened only when the default output device changes, avoiding repeated PortAudio reinitialization that left later streams silent, voice changes are applied before preview speech, and playback status stays in sync with the daemon.

## [1.2.0] - 2026-11-18

### Added

- Signed, notarized drag-to-Applications DMG with automatic first-launch voice engine setup.

### Fixed

- The speech daemon no longer keeps the audio output open while idle. It opens the stream to speak and closes it after 5 seconds of silence, so CoreAudio can sleep and battery drain drops.

## [1.1.0] - 2026-10-23

### Added

- Menu-bar popover with Read Selection, playback controls, a searchable voice picker with previews and a speed slider.
- Settings page: download Balanced (fp16) and Best (fp32) models, launch at login, Accessibility status and shortcuts.
- `parrot://open` and `parrot://settings`, and a Tinycast **Parrot: Settings** command.

### Changed

- Launch at login now uses macOS's login item service instead of System Events.
- The popover opens at the top of the screen when the menu-bar icon is hidden behind the notch.

## [1.0.0] - 2026-10-23

### Added

- Menu-bar app that reads the selected text aloud with Kokoro, fully offline.
- Hotkeys: ⌥Esc read or stop, ⌥⇧Esc pause or resume, Esc stop while speaking.
- Menu with pause, skip sentence, stop, speed (0.8×–2.5×) and 28 English voices.
- `parrot://` URL scheme and Tinycast custom commands.
- One-command `install.sh` with the Kokoro model bundled.
