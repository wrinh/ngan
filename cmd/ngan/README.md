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

To time the current native engine on your own WAV, run this from the repository root in PowerShell:

```powershell
$env:NGAN_BENCH_WAV = (Resolve-Path .\speech.wav).Path
moon test --target native --release cmd/ngan/benchmark_wbtest.mbt
Remove-Item Env:NGAN_BENCH_WAV
```

The benchmark decodes the WAV once, warms up each analysis once and reports
the mean in milliseconds over seven runs (five for Voice report and Bark,
three for CPPS). The separate PowerCepstrogram measurement is included in
the full CPPS time. Without `NGAN_BENCH_WAV` the benchmark returns immediately.

Original v0.6.0 warm means before the native logarithm and FFT optimizations
(`ngan` `@bench.monotonic_clock` vs Praat 7.0 `stopwatch`):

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

### Native logarithm and FFT results

The same benchmark harness ran against `70a7594` and the single-threaded engine
after the logarithm and FFT changes, before the pitch changes below,
on Windows x64 with MSVC and the original `bench_5s.wav`. Each column shows
the median of five warm means, alternating which build ran first. Praat
was not rerun. All 14 CLI outputs matched byte for byte on this recording.

| Analysis | Before (ms) | After (ms) | Speedup |
| --- | ---: | ---: | ---: |
| PowerCepstrogram alone | 126.26 | 31.38 | 4.02× |
| CPPS including PowerCepstrogram | 646.70 | 373.27 | 1.73× |
| MelSpectrogram | 4.03 | 2.16 | 1.86× |
| MFCC | 4.19 | 2.35 | 1.78× |
| BarkSpectrogram | 4.13 | 2.65 | 1.56× |
| Pitch (filtered ac) | 12.62 | 9.43 | 1.34× |
| Formant (burg) | 17.06 | 14.64 | 1.17× |
| Spectrogram | 4.10 | 3.53 | 1.16× |
| Harmonicity (ac) | 20.14 | 17.61 | 1.14× |
| Harmonicity (cc) | 5.58 | 5.05 | 1.11× |
| Voice report | 30.99 | 28.10 | 1.10× |
| Pitch (ac) | 7.99 | 7.50 | 1.06× |
| Pitch (cc) | 22.41 | 21.47 | 1.04× |
| PSOLA (+3 st) | 10.41 | 10.08 | 1.03× |
| Intensity | 0.84 | 0.86 | 0.98× |

### Native pitch parallelism

Pitch AC, filtered AC, CC and both harmonicity methods share the frame
dispatcher. Set `NGAN_THREADS=1` to run serially, including when running many
files concurrently. The default cap is 8 workers including the calling
thread. The maximum is 16, limited by the logical CPU count and at least
48 frames per worker. Fewer than 128 frames always run serially.

Each worker gets a private sample interval with overlapping margins and
its own FFT scratch. This costs about one extra copy of the input plus
worker buffers. Workers use the original time grid and recording-wide
peak. A single Viterbi pass follows the ordered merge. The DSP stays in
MoonBit. A native-only [C shim](../../analysis/pitch_threads.c) dispatches
jobs via the Windows thread pool or POSIX threads. Wasm uses the existing
SDK Worker APIs.

To reproduce the three pitch timings in PowerShell, set the input path
and repeat the test with different thread caps.

```powershell
$env:NGAN_BENCH_WAV = (Resolve-Path .\speech.wav).Path
$env:NGAN_BENCH_PITCH_ONLY = "1"
$env:NGAN_THREADS = "8"
moon test --target native --release cmd/ngan/benchmark_wbtest.mbt
Remove-Item Env:NGAN_THREADS, Env:NGAN_BENCH_PITCH_ONLY, Env:NGAN_BENCH_WAV
```

The table shows milliseconds for the same 5 s, 16 kHz recording on
Windows x64 (MSVC release, 32 logical processors). Each entry is the
median of five warm means of 21 calls, rotating the configuration order
each round. Timings include frame dispatch and merging, and exclude CLI
startup, WAV decoding and output. The baseline was remeasured after the
logarithm and FFT changes. The 1-worker column includes interleaved sinc
recurrences, inline candidate storage and Viterbi buffer reuse.

| Analysis | Baseline | Cap 1 | Cap 4 | Cap 8 (default) | Cap 16 | Baseline / default |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Pitch (ac) | 8.64 | 6.99 | 2.77 | **2.00** | 1.95 | 4.32× |
| Pitch (cc) | 24.20 | 19.50 | 6.85 | **4.28** | 3.24 | 5.66× |
| Harmonicity (ac) | 18.50 | 16.94 | 6.21 | **4.19** | 4.22 | 4.42× |

Repeating the five rounds after the final dispatch cleanup gave higher
times for both builds on the same machine. Praat was not rerun. In
particular, the two Pitch AC medians fall on either side of the earlier
2.27 ms Praat measurement.

| Analysis (repeat) | Baseline | Cap 1 | Cap 4 | Cap 8 (default) | Cap 16 | Baseline / default |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Pitch (ac) | 10.16 | 7.51 | 3.69 | **2.58** | 2.30 | 3.93× |
| Pitch (cc) | 25.70 | 21.51 | 9.44 | **5.77** | 3.84 | 4.45× |
| Harmonicity (ac) | 23.35 | 20.56 | 9.50 | **6.18** | 5.40 | 3.78× |

On the first 250 ms of the recording all three ran serially with default
settings, taking 0.29, 0.80 and 0.60 ms respectively. All 14 CLI outputs
on the full recording matched the original build byte for byte.
