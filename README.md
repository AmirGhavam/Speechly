<p align="center">
  <img src="assets/banner.png" alt="Speechly Banner" width="100%" />
</p>

<h1 align="center">Speechly</h1>

<p align="center">
  <strong>Local, private Speech-to-Text &amp; Text-to-Speech studio for macOS</strong><br/>
  Powered by <code>whisper.cpp</code>, <code>Phonon-2</code>, and <code>Piper TTS</code> — running 100% on your Mac.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-blue?style=flat-square" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/arch-Apple%20Silicon-purple?style=flat-square" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-orange?style=flat-square" alt="Swift" />
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License" />
</p>

---

## Screenshots

<p align="center">
  <img src="assets/screenshot-stt.png" alt="Speechly — Speech-to-Text Mode" width="85%" />
</p>

> A short screen recording of the app is also available at [`assets/demo.mp4`](assets/demo.mp4).

---

## Overview

**Speechly** is a native SwiftUI macOS application that brings together fast, offline **Speech-to-Text (STT)** and **Text-to-Speech (TTS)** in a single clean interface. Transcribe audio/video files or song lyrics into plain text, subtitles, or synced `.lrc` lyrics — or type/paste text (including your transcription output) and synthesize natural-sounding speech locally.

---

## Features

### Speech-to-Text (STT)
- **Dual STT Backends**:
  - **Whisper (`whisper.cpp`)** — native C++ inference (`tiny`, `base`, `small`, `medium`, `large-v3-turbo`, `large-v3`, and English-only variants) with speed/accuracy ratings and multi-language translation.
  - **Phonon-2 (`fermion-research`)** — next-generation ASR models (`phonon-2`, `phonon-2.5`, `phonon-2.5-en`) with automatic catalog updates and version preservation so older downloaded models remain usable.
- **Music & Lyrics Mode**: Tuned for songs to avoid repeated lines, skip instrumental sections, and export synced `.lrc` lyric files.
- **Multiple Output Formats**: Plain text (`.txt`), timestamped `.srt` / `.vtt` subtitles, and `.lrc` lyrics.
- **Drag-and-Drop Media**: Supports audio and video files directly via macOS media decoding.

### Text-to-Speech (TTS)
- **Piper Neural Voices**: Browse and download from the full `rhasspy/piper-voices` catalog across dozens of languages and quality tiers (`x_low`, `low`, `medium`, `high`).
- **Shared Text Workspace**: Use the transcription output directly as TTS input, or write/edit your own text.
- **Speech Controls**: Built-in audio player with play/pause/scrubbing, speed control (`0.5×` – `2.0×`), and multi-speaker selection for multi-speaker voices.
- **Isolated Runtime Management**: One-click setup for `piper-tts` and `fermion-research` inside isolated Python environments under `~/Library/Application Support/WhisperStudio/runtimes/`.

---

## Requirements

- **macOS 14.0 (Sonoma)** or later (Apple Silicon)
- **Swift 5.9+** / Xcode Command Line Tools
- Optional (installed on demand from within the app for Phonon-2 / Piper):
  - `uv` or `python3`

---

## Building from Source

The included [`build_app.sh`](build_app.sh) script automatically downloads the prebuilt `whisper.xcframework` (`whisper.cpp`), compiles the app binary, renders the app icon, and packages `build/Speechly.app` and `build/Speechly.dmg`.

```bash
git clone https://github.com/AmirGhavam/Speechly.git
cd Speechly
./build_app.sh
```

Once built, open the app:

```bash
open "build/Speechly.app"
```

---

## Project Structure

```text
Speechly/
├── Package.swift                  # Swift Package Manager manifest
├── build_app.sh                   # .app & .dmg build script
├── Scripts/
│   └── make_icon.swift            # Programmatic macOS app icon generator
├── Sources/
│   └── WhisperStudio/
│       ├── WhisperStudioApp.swift # App entry point & menu commands
│       ├── Models.swift           # STT/TTS model catalogs & metadata
│       ├── Engine.swift           # whisper.cpp, Phonon-2, & Piper runners
│       ├── AppState.swift         # Observable application state & downloads
│       └── Views.swift            # SwiftUI interface
└── assets/
    ├── banner.png                 # README hero visual
    ├── screenshot-stt.png         # Speech-to-Text interface screenshot
    └── demo.mp4                   # Short app screen recording
```

---

## Privacy & Local Storage

All transcription, speech synthesis, and model inference run **locally on your Mac**. Downloaded models, voices, and isolated Python runtimes are stored locally in:

```text
~/Library/Application Support/WhisperStudio/
```

No audio, text, or API keys are sent to external servers for inference.

---

## License

This project is licensed under the [MIT License](LICENSE).
