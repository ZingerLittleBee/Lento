# Changelog

All notable changes to Lento are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.2] - 2026-12-10

### Fixed

- Long audio in file transcription and the local API is split at the same points on every run, so repeated transcriptions of a file match.
- Long English dictation keeps the space between sentences where the engine commits a segment.
- Dictation reads the chosen microphone directly, so a recording no longer starts on the system's default input or goes silent when the input is switched as it begins.
- A dictation in progress moves to the right input when a microphone is unplugged or reconnected, or when the system's default input changes while no microphone is chosen.
- A chosen microphone stays selected while it is disconnected. Lento records from the system's default input until it returns, and Settings and the menu bar show it as not connected.

## [0.1.1] - 2026-12-07

### Added

- An OpenAI-compatible local transcription API on `127.0.0.1`, with JSON, text, verbose JSON, SRT, and WebVTT output and streaming.

## [0.1.0] - 2026-12-07

### Added

- Push-to-talk dictation with a floating HUD, hands-free lock, undo, and insert or copy.
- File transcription with timestamped TXT, Markdown, and SRT export.
- History, a personal vocabulary, and model management for the Qwen3-ASR models.
- Custom rewrite styles with per-app rules and ready-made presets, run on a local Qwen3 model or an OpenAI-compatible endpoint.
- Automatic updates.
