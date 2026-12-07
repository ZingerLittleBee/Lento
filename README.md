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
- **Local API.** An OpenAI-compatible speech-to-text endpoint on `127.0.0.1`, so other tools can transcribe audio with Lento's models.
- **Automatic updates.** Lento checks for new versions once a day and installs them when it quits. Both can be turned off in the General settings page.

## Install

Download `Lento-X.Y.Z.dmg` from the [latest release](https://github.com/ZingerLittleBee/Lento/releases/latest), open it, and drag Lento into Applications. Lento needs an Apple Silicon Mac running macOS 14 or later. The app is signed with a Developer ID certificate and notarized by Apple, and it updates itself from then on.

Lento runs in the menu bar. On first launch it walks through the permissions below and downloads a speech model.

## Build requirements

- Apple Silicon Mac running macOS 14 or later
- Xcode with the Swift 6 toolchain and the Metal toolchain
- Rust (the version is pinned in `rust-toolchain.toml`) and CMake

## Build

```sh
make app
make run
```

`make app` builds the Rust core, builds the Swift app, and assembles a signed bundle at `dist/Lento.app`. The bundle is signed with the first Apple Development identity in the keychain and falls back to ad-hoc signing. Set `SIGN_IDENTITY` to choose another identity.

macOS ties the Microphone and Accessibility permissions to the code signature, so switching between a local build and the installed release asks for them again.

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

Audio never leaves the Mac. The local API listens on the loopback interface only. The network is used to download models and to check for updates. Text leaves the Mac only when a rewrite style is set to use an OpenAI-compatible endpoint, and then it goes to that endpoint.

## Local API

Turn on the API in the API settings page and Lento serves OpenAI's speech-to-text endpoints at `http://127.0.0.1:8686/v1` (the port is configurable). It accepts connections from this Mac only and ignores the API key, so any value works.

```sh
curl http://127.0.0.1:8686/v1/audio/transcriptions -F file=@recording.m4a
```

```python
from openai import OpenAI

client = OpenAI(base_url="http://127.0.0.1:8686/v1", api_key="lento")
with open("recording.m4a", "rb") as audio:
    print(client.audio.transcriptions.create(model="whisper-1", file=audio).text)
```

- `POST /v1/audio/transcriptions` takes a multipart `file` in any format macOS can decode (wav, mp3, m4a, flac, ogg, aiff, caf, mp4, mov, and more). `response_format` is `json`, `text`, `verbose_json`, `srt`, or `vtt`. `stream=true` sends `transcript.text.delta` and `transcript.text.done` events as each segment finishes. `prompt` is added to the vocabulary as context.
- `GET /v1/models` lists the active model. The `model` field of a request is ignored: transcription always uses the active model, vocabulary, and output style, the same as file transcription.
- Requests run one at a time, a request is cancelled when its client disconnects, and nothing is saved to the history.

## Layout

- `crates/lento-core` is a Rust static library that exposes the Chime voice engine through a small C ABI.
- `macos` is the Swift package for the app. AppKit hosts the menu bar item, windows, and HUD, and the views are written in SwiftUI.
- `macos/Resources` holds the bundle metadata, entitlements, and voice activity detection weights.

The app starts the recognition worker as a subprocess of itself (`Lento --voice-worker`), so a crash in the model runtime cannot take the app down, and the worker exits after an idle period to free memory.

## Releasing

Releases are built by GitHub Actions. `make publish` cuts the version locally, pushes the release commit and an annotated `vX.Y.Z` tag, then waits for the [release workflow](.github/workflows/release.yml) and checks the result.

```sh
make publish DRY_RUN=1        # print the plan and run the checks
make publish                  # patch bump from the newest release
make publish VERSION=0.2.0    # explicit version
make publish YES=1            # skip the confirmation prompt
```

Every change is recorded under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md) as it lands. Publishing renames that section to the new version and uses it verbatim as the release notes, both on GitHub and in the update window. The version is declared in `macos/Resources/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`, which are kept equal) and in the workspace `Cargo.toml`.

The tag push starts the workflow. It builds the app on a GitHub-hosted macOS runner, signs it with the Developer ID certificate from a temporary keychain, notarizes and staples both `Lento.app` and `Lento-X.Y.Z.dmg`, signs the DMG for Sparkle, writes `appcast.xml`, and creates the GitHub release with both files. The app reads its update feed from `https://github.com/ZingerLittleBee/Lento/releases/latest/download/appcast.xml`, so the newest release is always the one offered.

The workflow reads its credentials from the `release` environment, which only `v*` tags can deploy to:

| Secret | Contents |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate and private key as a base64 PKCS#12 file |
| `DEVELOPER_ID_P12_PASSWORD` | The password of that file |
| `ASC_API_KEY_P8` | An App Store Connect API key (Developer role) used by `notarytool` |
| `SPARKLE_ED_PRIVATE_KEY` | The Sparkle EdDSA private key, as exported by `generate_keys -x` |

| Variable | Contents |
| --- | --- |
| `DEVELOPER_ID_SHA1` | The SHA-1 fingerprint of the Developer ID identity |
| `ASC_API_KEY_ID`, `ASC_API_ISSUER_ID` | The key ID and issuer ID of the API key |
| `SPARKLE_PUBLIC_ED_KEY` | The public key, equal to `SUPublicEDKey` in `Info.plist` |

Keep a backup of the Sparkle private key. Without it, installed copies can no longer be updated.

## Credits

The speech recognition engine, model packs, and voice activity detection weights come from [Chime](https://github.com/tyrchen/chime) by Tian Chen. See [NOTICE](NOTICE).

## License

[MIT](LICENSE)
