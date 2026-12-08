<p align="center">
  <img src="Resources/icon.png" width="128" height="128" alt="Schwa icon" />
</p>

<h1 align="center">ə Schwa</h1>

<p align="center">
  <strong>Local speech-to-IPA macOS dictation built for talking to LLMs.</strong>
</p>

---

## Why phonemes instead of text?

Traditional speech recognition spends most of its capacity and latency on language modeling, spelling rules, and proper-noun guesses — and when it guesses wrong on a code identifier, library name, or mid-sentence language switch, it **destroys the acoustic signal** by forcing what you said into the wrong English word.

Frontier LLMs don't need clean orthography. They already read the International Phonetic Alphabet (IPA) across languages *and* already have your codebase, file names, and conversation context in their prompt.

**Schwa** skips spelling completely:

- **Multilingual & code-switching by default.** Powered by [PhoneticXEUS](https://huggingface.co/changelinglab/PhoneticXeus) (built on the XEUS speech encoder pretrained across **4,000+ languages**), mapping speech directly to 428 universal IPA phones with no language selector. Switch freely between English, Afrikaans, Spanish, German, Mandarin, or random CLI flags in a single sentence.
- **No hallucinations on silence.** Non-autoregressive CTC has no language model to invent `"Thank you for watching!"` out of background noise.
- **Fast & incremental, 100% local.** Runs natively on Apple Silicon via ONNX Runtime (~150–200 ms for a typical utterance, ~20× faster than real-time). Long recordings are chunked incrementally on natural pauses while you're still speaking so release stays snappy even after a long monologue. No cloud API, no audio leaves your Mac.
- **Zero-friction push-to-talk.** Lives in your menu bar as **`ə`**. Hold **Right `⌘`** (configurable to `Right ⌥`, `Fn`, or `None` for click-only recording) anywhere, speak, release — Schwa pastes `/ipa/` straight into your focused chat box.
- **Rhythmic pauses for free.** Derives natural phrase pauses (` ` / `|`) directly from CTC frame timestamps so unsegmented IPA stays easy for LLMs to parse.

Example output pasted directly into an LLM chat:

```text
/ɪzðɪssəmθɪ̃ŋjukʰæ̃nəndə˞stæ̃naʊ/
```

---

## Install

Download the signed & notarized Apple Silicon DMG from [**Releases**](https://github.com/semistrict/schwa/releases), drag **Schwa.app** to `/Applications`, and launch it.

1. On first launch, Schwa downloads the quantized `PhoneticXEUS` INT8 model (~582 MB) into `~/Library/Application Support/Schwa/Models/`.
2. Click **`ə`** in your menu bar to grant **Microphone** access (and **Accessibility** for automatic `⌘V` pasting — without Accessibility, Schwa still copies `/ipa/` to your clipboard).
3. Focus any LLM chat input, hold **Right `⌘`** (or click the record button in the menu bar), speak, and release.

---

## Build from Source

Requires macOS 14+ on Apple Silicon and Xcode / Swift 6.

```bash
./scripts/setup.sh      # downloads ONNX Runtime (arm64) + PhoneticXEUS INT8 model
./scripts/bundle.sh     # builds build/Schwa.app (add --embed-model for offline bundle)
open build/Schwa.app
```

### Signed & Notarized Release DMG

```bash
NOTARY_KEYCHAIN_PROFILE="your-profile" ./scripts/release.sh
```

### CLI Testing

```bash
swift run -c release schwa-cli path/to/audio.wav
```

---

## Architecture

- `Sources/COnnxRuntime` — Minimal C wrapper over ONNX Runtime C API with inline greedy CTC decoding.
- `Sources/SchwaCore` — `PhoneRecognizer` (vocab loading, timestamp pause formatting), `AudioRecorder` (`AVAudioEngine` mic capture + RMS meter), `AudioResampler` (16 kHz mono PCM), `ModelLocator`, and `ModelDownloader`.
- `Sources/SchwaApp` — Native AppKit/SwiftUI menu-bar app (`ə`), global push-to-talk `HotkeyMonitor`, floating translucent `RecordingHUD` pill, and clipboard/`⌘V` `TextInjector`.
- `Sources/SchwaCLI` — Command-line runner for WAV benchmarking.

---

## License & Credits

- **Schwa source code:** BSD 2-Clause License — see [LICENSE](LICENSE).
- **PhoneticXEUS model weights** (downloaded on first launch from Hugging Face): [changelinglab/PhoneticXeus](https://huggingface.co/changelinglab/PhoneticXeus) by Bharadwaj et al. ([arXiv:2603.29042](https://arxiv.org/abs/2603.29042)) and INT8 ONNX conversion by [allan-valin/phoneticxeus-onnx](https://huggingface.co/allan-valin/phoneticxeus-onnx), licensed under CC BY-NC-SA 4.0 (non-commercial use).
- **Inference runtime:** [ONNX Runtime](https://onnxruntime.ai) (MIT).
