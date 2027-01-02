# ngan Native CLI (`cmd/ngan`)

Standalone Praat-compatible acoustic analysis CLI compiled with MoonBit's `native` backend. Zero external runtime or audio codec dependencies (pure MoonBit RIFF/WAVE decoder & encoder, ~1.1 MB release binary).

## Build & Run

```bash
# Release native binary (_build/native/release/build/cmd/ngan/ngan[.exe])
moon build cmd/ngan --target native --release

# Run CLI & WAV codec unit tests
moon test --target native cmd/ngan

# Run directly via moon
moon run --target native cmd/ngan -- --help
```

## Supported Audio Formats

- **Input**: RIFF/WAVE (`.wav`), including PCM (8 / 16 / 24 / 32-bit), IEEE Float (32 / 64-bit), `WAVE_FORMAT_EXTENSIBLE`, arbitrary metadata chunks (`JUNK`, `LIST`, `INFO`, `AFsp`, etc.), mono or multi-channel (`--channel mix|1|2|...`), or `-` to read WAV bytes from `stdin`.
- **Output (`psola`)**: Mono RIFF/WAVE in 16-bit PCM (`--bit-depth 16`, default) or 32-bit IEEE Float (`--bit-depth 32`).

## Global Options

| Option | Description |
| --- | --- |
| `-f, --format <fmt>` | Output format: `json`, `csv`, `tsv`, `text`, `textgrid` |
| `-o, --output <path>` | Write output to file instead of `stdout` (`-o -` forces `stdout`) |
| `--channel <sel>` | Channel selector for multi-channel WAV: `mix` (default) or 1-based channel index |
| `--pretty` | Pretty-print JSON output with 2-space indentation |
| `-V, --version` | Print CLI version |
| `-h, --help` | Print help (works globally and per subcommand, e.g. `ngan pitch --help`) |

## Subcommands

| Command | Praat equivalent | Default format | Key options |
| --- | --- | --- | --- |
| `info <wav>` | Sound metadata + peak/RMS dBFS | `text` | `--channel` |
| `pitch <wav>` | `To Pitch (ac / cc / filtered ac)...` | `json` | `-m/--method`, `--floor`, `--ceiling`, `--time-step`, `--very-accurate`, `--voicing-threshold`, `--silence-threshold` |
| `intensity <wav>` | `To Intensity...` | `json` | `--min-pitch`, `--time-step`, `--no-subtract-mean` |
| `formants <wav>` | `To Formant (burg)...`, `Track...`, `FormantPath` | `json` | `--max-formants`, `--max-freq`, `--time-step`, `--window-length`, `--pre-emphasis`, `--track`, `--num-tracks`, `--formant-path`, `--middle-ceiling` |
| `voice-report <wav>` | Voice Report (F0, HNR, pulses, breaks, jitter, shimmer) | `text` | `--floor`, `--ceiling`, `--tmin`, `--tmax`, `--filtered-ac`, `--cpps` |
| `cpps <wav>` | `To PowerCepstrogram...` + `Get CPPS...` | `json` | `--floor`, `--time-step`, `--max-freq`, `--pre-emphasis` |
| `harmonicity <wav>` | `To Harmonicity (ac / cc)...` | `json` | `-m/--method` (`ac`/`cc`), `--min-pitch`, `--time-step`, `--silence-threshold`, `--periods-per-window` |
| `spectrogram <wav>` | `To Spectrogram / MelSpectrogram / BarkSpectrogram...` | `json` | `-s/--scale` (`linear`/`mel`/`bark`), `--window-length`, `--max-freq`, `--time-step`, `--freq-step` |
| `mfcc <wav>` | `To MFCC...` | `json` | `-c/--coeffs`, `--window-length`, `--time-step`, `--max-freq` |
| `spectral <wav>` | CoG + `To Ltas...` + Spectral Tilt (H1-H2 / H1*-H2*) | `json` | `--bandwidth`, `--floor`, `--ceiling`, `--max-formants`, `--max-freq` |
| `silences <wav>` | `To TextGrid (silences)...` / LTSF VAD | `textgrid` | `-m/--mode` (`silence`/`vad`), `--threshold-db`, `--min-silence`, `--min-sounding`, `--silent-label`, `--sounding-label` |
| `segments <wav> -t <tg>` | TextGrid interval summary + dynamic trajectory | `json` | `-t/--textgrid`, `--tier`, `--points`, `--include-empty`, `--track` |
| `psola <wav> -o <out.wav>` | TD-PSOLA resynthesis & `Change gender...` | WAV binary | `--pitch-scale`, `--pitch-shift`, `--duration-factor`, `--formant-shift`, `--pitch-median`, `--pitch-range`, `--bit-depth` |
| `analyze <wav>` | Combined intensity, pitch, formants, voice report & CPPS | `json` | `--frames`, `--min-pitch`, `--floor`, `--ceiling`, `--max-formants`, `--max-freq` |

## Examples

```bash
# Quick human-readable acoustic summary
ngan analyze -f text speech.wav

# Praat Voice Report + CPPS in pretty JSON
ngan voice-report --cpps -f json --pretty speech.wav

# Extract pitch (Praat 6.4+ filtered-ac) to CSV
ngan pitch -m filtered-ac --floor 50 --ceiling 800 -f csv speech.wav -o pitch.csv

# Track F1-F3 formants to TSV (or adaptive FormantPath ceiling selection)
ngan formants --track --num-tracks 3 -f tsv speech.wav
ngan formants --formant-path --middle-ceiling 5500 speech.wav

# Auto-segment silences (or LTSF VAD) to a Praat TextGrid, then summarize intervals
ngan silences speech.wav -o auto.TextGrid
ngan segments speech.wav -t auto.TextGrid --points 0.2,0.5,0.8 -f csv -o segments.csv

# Shift pitch +3 semitones and stretch duration by 1.1x via TD-PSOLA
ngan psola --pitch-shift 3 --duration-factor 1.1 speech.wav -o shifted.wav

# Praat Change gender (formant shift + target median pitch) to 32-bit float WAV
ngan psola --formant-shift 1.15 --pitch-median 210 --bit-depth 32 speech.wav -o changed.wav

# Pipe WAV via stdin and select channel 1 of a stereo recording
cat stereo.wav | ngan info --channel 1 -
```

## Performance vs Praat 7.0

Measured on Windows x64 (`ngan.exe` built with `moon build cmd/ngan --target native --release` / MSVC `/O2` vs native **Praat 7.0**) on the same 5.0 s 16 kHz mono speech-like WAV (80,000 samples, two 0.3 s unvoiced breaks).

### End-to-End CLI Wall-Clock (process startup + WAV decode + analysis + output)

Interleaved medians of 5 runs after 1 warmup (3 runs for CPPS):

| Command (5 s / 16 kHz) | `ngan.exe` (ms) | `Praat.exe --run` (ms) | Speedup (`Praat / ngan`) |
| --- | ---: | ---: | ---: |
| Startup + WAV load (`info`) | **20.89** | 81.95 | **3.92×** |
| `Intensity` | **21.69** | 85.74 | **3.95×** |
| `Pitch (ac)` | **32.60** | 85.91 | **2.64×** |
| `Pitch (cc)` | **46.11** | 92.10 | **2.00×** |
| `Pitch (filtered ac)` | **33.72** | 90.00 | **2.67×** |
| `Formant (burg)` | **38.23** | 101.64 | **2.66×** |
| `Spectrogram` | **26.63** | 88.10 | **3.31×** |
| `Harmonicity (ac)` | **53.64** | 100.81 | **1.88×** |
| `Harmonicity (cc)` | **26.44** | 87.42 | **3.31×** |
| `Voice report` | **52.76** | 104.60 | **1.98×** |
| `CPPS` | 630.90 | **545.19** | 0.86× |
| `MelSpectrogram` | **25.43** | 99.10 | **3.90×** |
| `BarkSpectrogram` | **25.02** | 179.68 | **7.18×** |
| `MFCC` | **24.62** | 94.45 | **3.84×** |
| `PSOLA (+3 st)` | **33.83** | 97.44 | **2.88×** |

### In-Process Pure Compute (excluding startup & I/O)

Warm means (`ngan` `@bench.monotonic_clock` vs Praat 7.0 `stopwatch`):

| Analysis (5 s / 16 kHz) | `ngan` native (ms) | Praat 7.0 C++ (ms) | Speedup (`Praat / ngan`) |
| --- | ---: | ---: | ---: |
| `BarkSpectrogram` | **4.12** | 86.91 | **21.10×** |
| `MFCC` | **4.10** | 9.63 | **2.35×** |
| `MelSpectrogram` | **3.90** | 8.91 | **2.28×** |
| `Intensity` | **0.91** | 1.38 | **1.52×** |
| `Formant (burg)` | **17.77** | 19.32 | **1.09×** |
| `Harmonicity (cc)` | 5.77 | **4.75** | 0.82× |
| `Voice report` | 31.32 | **24.92** | 0.80× |
| `CPPS` | 617.05 | **481.79** | 0.78× |
| `PSOLA (+3 st)` | 10.93 | **8.43** | 0.77× |
| `Pitch (filtered ac)` | 13.16 | **6.44** | 0.49× |
| `Harmonicity (ac)` | 20.87 | **8.93** | 0.43× |
| `Pitch (cc)` | 23.79 | **9.66** | 0.41× |
| `Spectrogram` | 4.28 | **1.62** | 0.38× |
| `Pitch (ac)` | 8.44 | **2.27** | 0.27× |
