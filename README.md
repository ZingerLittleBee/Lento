# Lento

Lento is a native macOS speech-to-text app. Hold a key, speak, release, and the text lands at the cursor. Recognition runs entirely on the Mac, using the offline voice engine from [Chime](https://github.com/tyrchen/chime).

## Features

- **Push-to-talk dictation.** Hold the trigger key (Right Option by default) to record and release to insert. Double-tap to lock hands-free mode, press Esc to cancel.
- **Floating HUD.** Shows the input level, a live preview of the text, and the outcome, with undo and copy.
- **Insert or copy.** Text is pasted into the frontmost app, or only copied to the clipboard. The previous clipboard content can be restored afterwards.
- **Output styles.** Verbatim, light cleanup (fillers removed, punctuation added), or written polish.
- **Custom rewrite styles.** Describe the format you want in a sentence, such as a Markdown to-do list, a work email, or an English translation, and Lento rewrites the dictation before inserting it. Styles can switch automatically per app and also apply to file transcripts. Rewriting runs on a local Qwen3 model or an OpenAI-compatible endpoint, and a set of presets is installed on first launch.
- **File transcription.** Drop audio or video files, or use Open With in Finder. Results are timestamped and export to TXT, Markdown, or SRT.
- **History.** Searchable, with copy, delete, Markdown export, and a retention period.
- **Vocabulary.** Names and jargon you add are written your way: Chinese homophones are rewritten to the listed form, Latin terms are normalized to the listed casing.
- **Model management.** Download the standard (0.6B) or Pro (1.7B) model, switch between them, or reuse models already downloaded by Chime.
- **Automatic updates.** Lento checks for new versions once a day and installs them when it quits. Both can be turned off in the General settings page.

## Requirements

- Apple Silicon Mac running macOS 14 or later
- Xcode with the Swift 6 toolchain and the Metal toolchain
- Rust (the version is pinned in `rust-toolchain.toml`) and CMake

## Build

```sh
make app
make run
```

`make app` builds the Rust core, builds the Swift app, and assembles a signed bundle at `dist/Lento.app`. The bundle is signed with the first Apple Development identity in the keychain and falls back to ad-hoc signing. Set `SIGN_IDENTITY` to choose another identity.

## Permissions

- **Microphone**, to hear you.
- **Accessibility**, to observe the trigger key and paste text into other apps.

Both are requested during onboarding and can be reviewed in the General settings page.

## Models

Models are downloaded from the Chime release assets, verified against pinned SHA-256 digests, and stored in `~/Library/Application Support/Lento/models`.

| Item | Download size | Purpose |
| --- | --- | --- |
| Standard 0.6B | 478 MB | Default recognition model |
| Pro 1.7B | 846 MB | Higher accuracy, more memory |
| Polish engine | 78 MB | Used only by the written polish style |

Audio never leaves the Mac. The network is used to download models and to check for updates. Text leaves the Mac only when a rewrite style is set to use an OpenAI-compatible endpoint, and then it goes to that endpoint.

## Layout

- `crates/lento-core` is a Rust static library that exposes the Chime voice engine through a small C ABI.
- `macos` is the Swift package for the app. AppKit hosts the menu bar item, windows, and HUD, and the views are written in SwiftUI.
- `macos/Resources` holds the bundle metadata, entitlements, and voice activity detection weights.

The app starts the recognition worker as a subprocess of itself (`Lento --voice-worker`), so a crash in the model runtime cannot take the app down, and the worker exits after an idle period to free memory.

## Credits

The speech recognition engine, model packs, and voice activity detection weights come from [Chime](https://github.com/tyrchen/chime) by Tian Chen. See [NOTICE](NOTICE).

## License

[MIT](LICENSE)
