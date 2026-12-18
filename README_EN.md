<p align="center"><img src="docs/images/koebridge-hero.webp" alt="KoeBridge: illustrated native macOS dictation settings and features" width="100%" /></p>

<h1 align="center">KoeBridge</h1>
<p align="center"><strong>Your voice, in the text field you're using.</strong><br />A native Swift menu-bar dictation app for macOS.</p>
<p align="center"><strong>macOS 15+</strong> · <strong>Apple Silicon / Intel</strong> · <a href="LICENSE">MIT License</a> · <a href="README.md">日本語</a></p>
<p align="center"><a href="#download">Download</a> · <a href="#quick-start">Quick start</a> · <a href="#features">Features</a> · <a href="#when-text-doesnt-appear">Troubleshooting</a> · <a href="#build-from-source">Build</a></p>

## Download

**[KoeBridge v2.1.0 (Build 101) — Universal macOS ZIP](https://github.com/ma-do-ka/KoeBridge/releases/download/v2.1.0/KoeBridge-v2.1.0-macOS-universal-development.zip)**  
[Release details](https://github.com/ma-do-ka/KoeBridge/releases/tag/v2.1.0)

The release has a single asset, the ZIP; there is no `SHA256SUMS.txt`. The ZIP is 10,388,767 bytes, with SHA-256 `4f3226ad5a3881132846eb46c53edb8d75363c57b5ff6bb40fe838ddbe264832`.

> [!IMPORTANT]
> After replacing the app, confirm **2.1.0 / ビルド：101** under **設定 → KoeBridgeについて**, and avoid launching an older copy from another folder.
>
> This is a **development build signed with an Apple Development certificate (not ad-hoc signed)**. It is not presented as an Apple-notarized distribution, so Gatekeeper may show a warning on first launch. Check where you downloaded it from and the SHA-256 above; if in doubt, build from source instead. Quit KoeBridge and back up your existing app before replacing it. macOS may require privacy permissions again. Do not disable macOS protections globally.

### Headsets in use

The following headsets are used for development and day-to-day dictation.

| Manufacturer and model | Connection used |
| --- | --- |
| **SENNHEISER ADAPT 130 USB II** | Wired USB connection |
| **SHOKZ OpenComm2 UC 2025** | Direct Bluetooth connection to the Mac, without a dedicated USB adapter |

This records the hardware in use, not a guarantee of compatibility in every environment. Microphone preparation time and stability during repeated Bluetooth use are still being evaluated.

## Quick start

### English setup & recovery (source feature)

In an app built with this change, open **設定 → KoeBridgeについて → English setup & recovery**. Expand the guide and select a task. The guide is in English; the destination pages remain in Japanese. This is not a language switch. In an earlier build, use the Japanese labels directly.

| In the guide | Where it takes you |
| --- | --- |
| Choose a speech engine | 音声入力 → 文字起こしの方法 |
| Check microphone access | 権限 → マイクの使用を許可 |
| Set up Gemini | AI・Gemini → Gemini APIキー |
| Set up AmiVoice | AmiVoice → AmiVoice APIキー |
| Check Accessibility | 権限 → 入力先へのアクセスを許可 |
| Check keyboard event access | 権限 → 文字の入力操作を許可 |
| Review recording shortcuts | ショートカット → 録音の開始・終了キー |
| Recover missing text | 履歴とデータ → 文字起こし履歴 |

Opening a destination does not grant permissions or switch engines. Cloud recognition can incur charges. Check the destination before retrying a partial or unconfirmed insertion. If the record is available, copy only what is missing.

1. Select the text field in your notes app, browser, editor, or chat.
2. Press your configured recording shortcut (for example, F8) and speak.
3. Press the same shortcut again to finish. KoeBridge attempts to type into the original field.

You can begin another recording immediately after stopping the previous one. If the original target changes or cannot be verified, automatic typing is blocked to avoid misdirected or duplicated text. You can copy the transcript from the **last ten local history entries**. Automatic typing is not guaranteed in every app.

## Features

| Feature | What it does |
| --- | --- |
| Speech engines | Gemini 3.5 Transcribe Live or AmiVoice (both cloud services; your own API key and internet required), or Apple on-device recognition on supported Macs. See [AmiVoice integration](docs/amivoice-and-benchmark.md) (Japanese) |
| Dictation controls | One shortcut starts and stops recording; selectable keys include F8 and right Command |
| Continuous dictation | Starts another take immediately; preserves result order and checks destination safety |
| Transcription style | Verbatim, readable, or AI-agent instruction formatting; no accuracy guarantee |
| Terminology assistance | Independent options for registered terms and developer/IT terms |
| Context review | Optional limited punctuation cleanup or additional audio comparison; re-recognition uses extra API time and charges |
| History and usage | Last ten transcript entries, local usage statistics, copy-to-clipboard recovery |
| Opt-in diagnostics | Prioritizes delivery milestones and summarizes build, target app, event posting and read-back outcomes per recording without recording content |
| Silence safety | On-device SoundAnalysis speech verification, rather than energy fluctuations alone. Uncertain recognized text is kept for review, not automatically typed |

This is a native Swift app and needs no Electron runtime or always-on Python/web server. Relative speed, CPU use, and memory use have not been benchmarked against competitors.

## Settings

Open **KoeBridge → 設定…** from the menu bar:

- **音声入力**: Recognition engine (Gemini / AmiVoice / Apple) and automatic typing.
- **AI・Gemini**: Gemini API key (saved in macOS Keychain), transcription style, terminology assistance, context checks.
- **AmiVoice**: AmiVoice API key (saved in macOS Keychain), recognition engine, privacy and cost.
- **ショートカット**: Recording key and other shortcuts.
- **権限**: Microphone, Accessibility, event-posting and related permission status.
- **履歴とデータ**: Local history, usage counts, and opt-in troubleshooting records (default OFF).
- **KoeBridgeについて**: Version and update checking; no unattended installation.

## When words appear without speaking

Build 29's RMS/modulation thresholds could accept fluctuating environmental noise as speech. **Build 30 replaces that admission decision with Apple's on-device sound classifier.** It holds leading audio in RAM until speech is independently confirmed, preserves a short lead-in before the first speech window, and defers Gemini's activity-start notification until audio is actually submitted. Thinking pauses after admission do not end the recording.

An unconfirmed, failed or timed-out classification cannot authorize live transcript display or automatic typing. Nonzero uncertain audio can still be recognized after stopping, with any resulting text available in local history. This can delay the first preview or require manual recovery of a quiet/short utterance. The classifier is not infallible and does not distinguish the user's intention from a television or another person's voice. Words such as “GitHub” are **not blacklisted**, and vocabulary selections are unchanged.

See the [Build 30 release notes and validation limits](docs/releases/v1.1.3.md). The user's real microphone, room noise, recognition API and target-app workflow are not validated by CI. The current release retains these safeguards.

## When text doesn't appear

1. Click the desired text field **before starting recording**. Check whether focus changed during dictation.
2. Open **設定 → 権限** to inspect Accessibility and event-posting permissions; they may need reapproval after replacing the app.
3. Recover the recognized text via **認識履歴（直近10件）…** in the menu bar.
4. For recurring failures, turn on **設定 → 履歴とデータ → 問題調査用の記録を残す**. Reproduce the problem and inspect `~/Library/Logs/KoeBridge.log` (and `.log.1` if present). The `input_summary v=2` sections help locate a recording's target and outcome even when its time is unknown. See the [diagnostic guide](docs/input-diagnostics.md) and [v1.1.4 notes](docs/releases/v1.1.4.md).

Diagnostics remain off by default, use the retention limits shown in Settings, and **do not log transcripts, input-field contents, audio, API keys, window titles, URLs or content hashes**. Logs are not uploaded automatically. A trace from the affected Mac is required to establish the actual cause of an intermittent failure; old traces can be lost to rotation.

## API cost and privacy

Gemini mode uploads microphone audio to the Google API and may incur usage fees. AmiVoice mode uploads microphone audio to the AmiVoice cloud (recognition uses its `nolog`, no-log-storage endpoint) under your own API key and may also incur usage fees; check the in-app explanation before enabling optional vocabulary sync. See [AmiVoice integration](docs/amivoice-and-benchmark.md) (Japanese). Apple's on-device mode, where supported, does not require a Gemini API key. Speech classification itself runs on the Mac without an additional external API call; Gemini recognition, including review-only recovery after stopping, may still incur normal API charges.

Google AI Pro membership alone does not imply free or unlimited Gemini API access; check your actual billing eligibility. KoeBridge does not set an automatic spending limit for either cloud API.

Transcript history retains up to 500 **plaintext** entries locally; protect your Mac account and backups. Audio retention is independently opt-in (default OFF), using separate WAV files for at most 7 days / 250 MB total / 14 MB PCM per record. See [meeting mode, retention and replay](docs/meeting-and-retention.md). See [cost estimates](docs/cost-estimate.md) and [security details](SECURITY.md).

## Build from source

On macOS with Swift/Xcode Command Line Tools installed:

```bash
git clone https://github.com/ma-do-ka/KoeBridge.git
cd KoeBridge
bash scripts/verify_and_build.sh --open
```

The script runs tests, builds and verifies `dist/KoeBridge.app`. It normally requires an appropriate signing identity; for **local development testing only**, explicitly allow an ad-hoc signature:

```bash
KOEBRIDGE_ALLOW_ADHOC=1 bash scripts/verify_and_build.sh --open
```

For separate test runs:

```bash
swift test --parallel
swift run -c release KoeBridgeSelfTest
```

See [test coverage and limitations](TEST_REPORT.md). CI cannot establish that each user's microphone, Gemini connection, macOS permissions or target editor will work.

## Recent changes

- [v2.1.0 / Build 101](https://github.com/ma-do-ka/KoeBridge/releases/tag/v2.1.0): Current development release; see Download above and the release page for the asset and cautions.
- [v1.1.4 / Build 31](docs/releases/v1.1.4.md): Retains important delivery evidence and adds per-recording summaries; does not relax input safety checks.
- [v1.1.3 / Build 30](docs/releases/v1.1.3.md): Replaces Build 29's inadequate energy-only gate with native speech classification and deferred leading-audio admission.
- [v1.1.2](docs/releases/v1.1.2.md): Opt-in input-failure diagnostics, clear AX-unavailable vs. actual selection/focus changes, restored AX messaging timeout.
- [v1.1.1](docs/releases/v1.1.1.md): Refactoring and recovery/cancellation fixes.
- [v1.1.0](docs/releases/v1.1.0.md): Continuous dictation, explicit activity start/end, independent assistance switches.

[All releases](https://github.com/ma-do-ka/KoeBridge/releases) · [Japanese README](README.md)

---

**MIT License** — You may fork, modify and redistribute while retaining the required notices. KoeBridge is an independent project and is not affiliated with Google or Apple.
