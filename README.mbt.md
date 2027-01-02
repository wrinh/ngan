# ngan

[English](README.md) · [简体中文](README.zh-CN.md)

[![CI](https://github.com/wrinh/ngan/actions/workflows/ci.yml/badge.svg)](https://github.com/wrinh/ngan/actions/workflows/ci.yml)
[![npm version](https://img.shields.io/npm/v/@wrinh/ngan.svg?logo=npm)](https://www.npmjs.com/package/@wrinh/ngan)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)
[![MoonBit WasmGC](https://img.shields.io/badge/MoonBit-WasmGC-purple.svg)](https://www.moonbitlang.com/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen.svg)](npm/package.json)

**ngan [ŋan]** (「[言](https://xtext.kkn.moe/?q=%E8%A8%80&mode=default)」) is a [Praat](https://www.fon.hum.uva.nl/praat/)-compatible acoustic analysis and TD-PSOLA speech manipulation engine written in pure [MoonBit](https://www.moonbitlang.com/), compiled to **WebAssembly GC**. It ports Praat's core acoustic analyzers and manipulation algorithms from scratch with zero dependencies beyond `moonbitlang/core`, enabling browser, Worker, and Node.js applications to obtain Praat-grade numbers without shipping a 20 MB Emscripten build of the C++ original.

## Implemented Praat Commands

| ngan entry point | Praat command | Algorithm |
| --- | --- | --- |
| `@ngan.intensity` | `To Intensity...` | Kaiser-20 windowed mean power, dB SPL re 2e-5 Pa |
| `@ngan.pitch_ac` | `To Pitch (ac)...` | Boersma (1993) autocorrelation + Viterbi path finder |
| `@ngan.pitch_cc` | `To Pitch (cc)...` | Forward cross-correlation (`FCC_NORMAL`) + Viterbi path finder |
| `@ngan.pitch_filtered_ac` | `To Pitch (filtered ac)...` | Praat 6.4+ Gaussian-attenuated autocorrelation + Viterbi path finder |
| `@ngan.harmonicity_ac` / `harmonicity_cc` | `To Harmonicity (ac/cc)...` | HNR (dB) via Gaussian-window AC / cross-correlation |
| `@ngan.point_process_cc` | `To PointProcess (periodic, cc)...` | Cross-correlation glottal pulse extraction |
| `@ngan.jitter` / `shimmer` / `voice_breaks` / `voice_report` | `Voice report...` | Local/RAP/PPQ5/DDP jitter, local/dB/APQ3/5/11/DDA shimmer, unvoiced fraction & voice breaks |
| `@ngan.formants` | `To Formant (burg)...` | Gaussian window + Burg LPC + polynomial roots |
| `@ngan.formant_path` | `To FormantPath (burg)...` | Common-grid candidates with optional path search |
| `@ngan.detect_silences` | `To TextGrid (silences)...` | Hann passband, relative intensity threshold, minimum durations |
| `@ngan.detect_speech_activity` | `To TextGrid (speech activity, LTSF)...` | Long-term spectral flatness with optional intensity gating |
| `@ngan.lpc_burg` | `To LPC (burg)...` | Windowed predictor coefficients and residual energy |
| `@ngan.spectrum` / `spectrum_to_cepstrum` | `To Spectrum (fast)` / `To Cepstrum` | Complex FFT and signed real cepstrum |
| `@ngan.change_gender` | `Change gender...` | Sampling-rate shift, pitch and duration correction by TD-PSOLA |
| `@ngan.track_formants` | `Formant: Track...` | Viterbi dynamic-programming formant trajectory tracker |
| `@ngan.spectrogram` | `To Spectrogram...` | Gaussian-windowed FFT power spectrogram (Pa²/Hz) |
| `@ngan.mel_spectrogram` / `bark_spectrogram` | `To MelSpectrogram...` / `To BarkSpectrogram...` | Mel triangular & Bark Sekey–Hanson auditory filterbanks (dB SPL) |
| `@ngan.mfcc` / `mel_spectrogram_to_mfcc` | `To MFCC...` | Praat's unnormalized DCT-II over Mel filterbank energies |
| `@ngan.power_cepstrogram` / `cpps` | `To PowerCepstrogram...` / `Get CPPS...` | Squared real cepstrum + 2D smoothing + robust/OLS tilt regression CPPS (dB) |
| `@ngan.ltas` / `spectrogram_to_ltas` | `To Ltas...` | Long-Term Average Spectrum (dB/Hz), band means & slope |
| `@ngan.center_of_gravity` / `spectral_tilt` | `Get centre of gravity...` | Spectral centroid, spectral slope, H1–H2, Iseli et al. H1\*–H2\*, H1–A1..A3 |
| `hz_to_semitones` / `erb` / `mel` / `bark` | `hertzToSemitones/Erb/Mel/Bark` | Praat psychoacoustic frequency scale conversions |
| `@ngan.parse_textgrid` / `analyze_textgrid_segments` | `.TextGrid` + interval queries | Long/Short/Chronological TextGrid parser + F0, F1–F3, intensity & 20%–50%–80% segment summaries |
| `@ngan.to_manipulation` / `resynthesize_psola` | `To Manipulation` / OLA resynthesis | TD-PSOLA pitch contour & duration-tier manipulation |

The analysis routines are derived from Praat. See the [Praat parity notes](#praat-parity-notes) for numerical conventions, reference tests and remaining differences.

## Quick start (MoonBit)

```bash
moon check --target all                        # typecheck native & wasm-gc
moon test                                      # run all unit, whitebox, blackbox & README doc tests
moon run cmd/main                              # CLI demo: synthesize a vowel, analyze it
moon build --target wasm-gc --release          # produce _build/wasm-gc/release/build/web/web.wasm
moon build cmd/ngan --target native --release  # produce standalone native CLI binary
moon test --target native cmd/ngan             # run native CLI & WAV codec tests
```

The CLI demo prints (synthetic two-formant vowel, 219.2 Hz voicing, 16 kHz):

```text
intensity frames: 117, mid-frame 107.3 dB SPL
pitch: 97/97 voiced frames, mean f0 219.17 Hz
formants: 152 frames, mean F1 566 Hz, mean F2 1519 Hz
spectrogram: 496 frames x 160 bands, peak band 406.25 Hz
```

## MoonBit Usage

The root package is the public facade. The simple positional ABI:

```moonbit nocheck
pub fn analyze_intensity(samples : FixedArray[Double], sample_rate : Double, min_pitch : Double) -> IntensityTier

pub fn analyze_pitch(samples : FixedArray[Double], sample_rate : Double, pitch_floor : Double, pitch_ceiling : Double) -> PitchTier

pub fn analyze_pitch_filtered_ac(samples : FixedArray[Double], sample_rate : Double, pitch_floor : Double, pitch_ceiling : Double) -> PitchTier

pub fn analyze_formants(samples : FixedArray[Double], sample_rate : Double, max_formants : Int32, max_formant_freq : Double) -> FormantTier

pub fn analyze_spectrogram(samples : FixedArray[Double], sample_rate : Double, window_length : Double, maximum_frequency : Double, time_step : Double, frequency_step : Double) -> Spectrogram

pub fn analyze_cpps(samples : FixedArray[Double], sample_rate : Double) -> Double?

pub fn analyze_mfcc(samples : FixedArray[Double], sample_rate : Double, number_of_coefficients : Int32) -> Mfcc

pub fn analyze_all(...) -> AcousticAnalysisResult
```

A full analysis of a 220 Hz sine (this example is executed as a test by `moon test`):

```mbt check
///|
test {
  let fs = 16000.0
  let n = 16000
  let samples : FixedArray[Double] = FixedArray::make(n, 0.0)
  for i in 0..<n {
    samples[i] = @math.sin(2.0 * @math.PI * 220.0 * i.to_double() / fs)
  }
  let result = @ngan.analyze_all(samples, fs, 100.0, 75.0, 600.0, 5, 5500.0)
  // Intensity of a unit-amplitude sine: 10 log10(0.5 / 4e-10) dB SPL.
  inspect(
    result.intensity_values[result.intensity_values.length() / 2],
    content=(
      #|90.96910013304635
    ),
  )
  // Pitch of a perfectly periodic signal is recovered to well below 0.1%.
  guard result.pitch_frames[result.pitch_frames.length() / 2].frequency
    is Some(f0) else {
    fail("a pure sine must be voiced")
  }
  inspect(
    f0,
    content=(
      #|219.99960579161856
    ),
  )
}
```

Segment-level summarization from a Praat `.TextGrid` (F0, F1–F3, intensity, and 20%–50%–80% trajectory points):

```mbt check
///|
test {
  let fs = 16000.0
  let samples : FixedArray[Double] = FixedArray::make(16000, 0.0)
  for i in 0..<16000 {
    samples[i] = @math.sin(2.0 * @math.PI * 220.0 * i.to_double() / fs)
  }
  let tg_src =
    #|File type = "ooTextFile"
    #|Object class = "TextGrid"
    #|xmin = 0
    #|xmax = 1.0
    #|tiers? <exists>
    #|size = 1
    #|item []:
    #|    item [1]:
    #|        class = "IntervalTier"
    #|        name = "vowels"
    #|        xmin = 0
    #|        xmax = 1.0
    #|        intervals: size = 1
    #|        intervals [1]:
    #|            xmin = 0.2
    #|            xmax = 0.8
    #|            text = "a"
  let segs = @ngan.analyze_textgrid_segments(
    samples,
    sample_rate=fs,
    tg_src,
    tier_name="vowels",
  )
  assert_eq(segs.length(), 1)
  assert_eq(segs[0].trajectory.length(), 3)
  assert_true(segs[0].f0_mean is Some(_))
  assert_true(segs[0].intensity_mean is Some(_))
}
```

Every analyzer also has a fully parameterized form with labeled, defaulted arguments mirroring the Praat dialog boxes:

```moonbit nocheck
@ngan.pitch_filtered_ac(
  samples,
  sample_rate~ = 16000.0,
  pitch_floor~ = 50.0,
  pitch_ceiling~ = 800.0,
  very_accurate~ = false,
  attenuation_at_top~ = 0.03,
  voicing_threshold~ = 0.50,
  silence_threshold~ = 0.09,
  octave_cost~ = 0.055,
  octave_jump_cost~ = 0.35,
  voiced_unvoiced_cost~ = 0.14,
)
```

### Result types

```moonbit nocheck
///|
pub(all) struct PitchFrame {
  time : Double
  frequency : Double?
  strength : Double
} // None = unvoiced

///|
pub(all) struct FormantValue {
  frequency : Double
  bandwidth : Double
} // Hz

///|
pub(all) struct FormantFrame {
  time : Double
  formants : Array[FormantValue]
} // F1 < F2 < ...

///|
pub(all) struct IntensityTier {
  t1 : Double
  dt : Double
  values : FixedArray[Double]
} // dB SPL
```

Wasm-GC struct references cross the JS boundary without JSON copies: hand the engine a `FixedArray[Double]` of PCM samples and read back the typed results.

## JavaScript / TypeScript SDK (`@wrinh/ngan` in `npm/`)

An npm-ready TypeScript wrapper lives in [`npm/`](npm/README.md) (`@wrinh/ngan`) with zero runtime dependencies, full `.d.ts` types, a Web Audio API decoding/resampling bridge (`decodeAudio`), an out-of-the-box Web Worker client (`createNganWorker`) with overlap-save chunked long-audio analysis (`analyzeLongAudio` / `streamLongAudio` + `onProgress`), and real-time microphone streaming powered by an `AudioWorklet` + WASM-side O(1) ring buffer (`startMicrophoneStream` / `createStreamSession`).

> **Runtime requirements**: WebAssembly GC + standard 128-bit WebAssembly SIMD (`f64x2`) + `wasm:js-string` builtins (Chrome 130+, Firefox 134+, Safari 18.4+, or Node.js 22+).

```ts
import { createNgan, createNganWorker, decodeAudio } from '@wrinh/ngan';

// 1. Direct synchronous analysis on decoded audio
const ngan = await createNgan();
const { samples, sampleRate } = await decodeAudio(audioFile, { targetSampleRate: 16000 });
const result = ngan.analyzeAll(samples, sampleRate, {
  pitch: { method: 'filtered_ac' },
  spectrogram: true,
});
const { cppsDb } = ngan.analyzeCpps(samples, sampleRate);
const voice = ngan.analyzeVoiceReport(samples, sampleRate);
const shifted = ngan.manipulatePsola(samples, sampleRate, {
  pitchShiftSemitones: 3,
  durationFactor: 1.2,
});

// 2. Off-thread Web Worker + overlap-save chunked long-audio analysis
const worker = await createNganWorker();
const longResult = await worker.analyzeLongAudio(samples, sampleRate, {
  chunkDurationSeconds: 20,
  overlapDurationSeconds: 0.5,
  pitch: { method: 'filtered_ac' },
  formants: { track: true },
  mfcc: true,
  onProgress: (p) => console.log(`${p.percent.toFixed(1)}%`),
});
await worker.terminate();

// 3. Real-time microphone streaming via AudioWorklet + WASM ring buffer
const mic = await ngan.startMicrophoneStream({
  sampleRate: 16000,
  onFrame(frame) {
    console.log(frame.time, frame.pitch.frequency, frame.formants, frame.intensityDb);
  },
});
```

Build and test the npm SDK locally (requires Node.js 22+):

```bash
npm --prefix npm install
npm --prefix npm run build
npm --prefix npm test
```

## Native CLI (`cmd/ngan`)

A standalone native CLI compiled with MoonBit's `native` backend lives in [`cmd/ngan/`](cmd/ngan/README.md). It ships with a zero-dependency pure-MoonBit RIFF/WAVE decoder & encoder (8/16/24/32-bit PCM, 32/64-bit IEEE float, `WAVE_FORMAT_EXTENSIBLE`, multi-channel selection/downmix, and `stdin` piping via `-`) and exposes 14 subcommands (`info`, `pitch`, `intensity`, `formants`, `voice-report`, `cpps`, `harmonicity`, `spectrogram`, `mfcc`, `spectral`, `silences`, `segments`, `psola`, `analyze`) outputting JSON, CSV, TSV, human-readable text, Praat `.TextGrid`, or resynthesized `.wav`.

```bash
moon build cmd/ngan --target native --release
./_build/native/release/build/cmd/ngan/ngan analyze -f text speech.wav
./_build/native/release/build/cmd/ngan/ngan voice-report --cpps -f json --pretty speech.wav
./_build/native/release/build/cmd/ngan/ngan psola --pitch-shift 3 --duration-factor 1.1 speech.wav -o shifted.wav
```

## Package layout

```text
ngan
├── moon.mod / moon.pkg   # module + root facade package
├── lib.mbt               # analyze_intensity / analyze_pitch / analyze_formants / analyze_all / ...
├── types/                # shared result types + Semitone/ERB/Mel/Bark conversions
├── math/                 # Complex, Bessel I0, Durand-Kerner polynomial roots, libm re-exports
├── dsp/                  # SoA V128 SIMD radix-4/radix-2 FFT, target-aware f64x2 lane shuffles, half-length real FFT/IFFT & cross-correlation, Kaiser/Hann/Gaussian windows, V128 polyphase sinc resampler, V128 Burg LPC
├── analysis/             # intensity, pitch (ac/cc/filtered ac), harmonicity, point_process, jitter/shimmer & voice breaks, formants & tracking, spectrogram, cepstrum/CPPS, Mel/Bark/MFCC, TD-PSOLA, ltas, spectral_features, segment_summary
├── textgrid/             # Praat .TextGrid parser & serializer (Long, Short, Chronological)
├── web/                  # WASM-GC FFI boundary (web.mbt) powering @wrinh/ngan
├── npm/                  # TypeScript npm SDK, Web Worker wrapper, chunked analysis & AudioWorklet streaming
├── cmd/ngan/             # standalone native CLI (`supported_targets = "native"`, pure MoonBit WAV codec)
└── cmd/main              # demo executable
```

## Tone contours, alignment and corpus analysis

```mbt check
///|
test {
  let x = FixedArray::make(4000, 0.0)
  let fs = 16000.0
  let grid = @ngan.detect_silences(x, sample_rate=fs)
  let batch = @ngan.analyze_textgrid_batch([
    ("sample", x, fs, @ngan.to_textgrid_string(grid)),
  ])
  assert_true(batch[0].1 is Ok([row]) && row.label == "silent")
  let pitch = @ngan.pitch_ac(x, sample_rate=fs)
  let tone = @ngan.tone_contour(pitch, count=11)
  assert_true(tone.points[0].level is None)
  assert_true(@ngan.five_level(200.0, 100.0, 400.0) == Some(3))
  let match_result = @ngan.dtw([1.0, 2.0], [1.0, 1.0, 2.0], radius=1).unwrap()
  assert_true(match_result.cost == 0.0)
}
```

`tone_contour` normalizes voiced log F0 against the full tier or explicit speaker bounds. Each point includes the frequency, semitones relative to the geometric mean, population z-score, normalized position and five-level value. Unvoiced points stay missing. `dtw` accepts flattened feature rows with `dimensions` columns and returns a closed, zero-based path, cumulative Euclidean cost and mean cost per step. `analyze_textgrid_batch` preserves input order and returns a separate result or parse error per recording.

The [SDK guide](npm/README.md#speech-analysis-and-corpus-workflows) covers the corresponding engine and Worker methods. The new methods operate on whole recordings or explicitly supplied sequences.

## Praat parity notes

Where the original engine specification and the Praat sources disagree, ngan follows **Praat's behavior**, specifically:

- **Kaiser-20 intensity window**: Praat's shape factor is `beta = 2 pi^2 + 0.5` (≈ 20.24, sidelobes below −100 dB) over a *physical* window of `6.4 / min_pitch` s; the `3.2 / min_pitch` figure is the *effective* length.
- **Energy weighting**: `sum w (x - mean)^2 / sum w` with the *unweighted* window mean subtracted (Praat), not `sum w^2 x^2 / sum w^2`.
- **Pitch window**: Praat's periodic Hann `0.5 - 0.5 cos(2 pi (i + 1) / (N + 1))`; the local mean is measured over ±1 longest *period*, not over the window.
- **Autocorrelation normalization**: `rx = (ra(tau)/ra(0)) / (rw(tau)/rw(0))` — both the sound and the window autocorrelations are normalized at zero lag, then peak refinement maximizes the Hanning-tapered sinc interpolation of Boersma (1993) eq. (22) via Brent's method (`min(70, halfWindow - 1 - tau)` taps for `AC_HANNING` / `FCC_NORMAL` matching Praat's `SINC70`, and up to `min(500, halfWindow - 1 - tau)` taps for `AC_GAUSS`).
- **Filtered AC pitch (Praat 6.4+)**: applies Praat's Gaussian frequency-domain attenuation filter (`attenuation_at_top` at `pitch_ceiling`) prior to autocorrelation, with Praat 6.4+ default thresholds (`50–800 Hz`, `voicing_threshold = 0.50`, `silence_threshold = 0.09`, `octave_cost = 0.055`) and optional 6-period Gaussian `very_accurate` mode.
- **Unvoiced hypothesis**: Praat's silence-aware strength `voicing_threshold + max(0, 2 - intensity / (silence_threshold / (1 + voicing_threshold)))`, and jump / switch costs scaled by `0.01 / dt`.
- **FormantPath** uses the middle ceiling's time grid for all Burg candidates. Set `find_path=false` for Praat's initial middle selection. The default search follows Praat 7.0 Path finder, including its extra unmodulated cost after the first frame and maximum final-column selection. Set `praat_path=false` for minimum accumulated cost. The local stress uses bandwidth-weighted Legendre fits with a 35 ms window, three coefficients for each of four tracks and power 1.25. A one-sided Jacobi SVD uses a relative cutoff of 1e-5. LPC gain controls the sigmoid intensity weight (5 dB step). Missing fits contribute zero stress cost and are reported as `None`.
- **Silence detection** uses a threshold relative to the parabolically interpolated intensity maximum. The SDK marks a digitally silent recording or one too short to measure as silent.
- **Speech activity** uses a Hanning spectrogram, 100 ms power averaging and 300 ms trailing flatness by default (`adaptive=false` / `mode: 'praat'`), matching Praat 7.0's LTSF. The combined, intensity and spectral decisions are returned as separate TextGrid tiers; use `threshold_db=-50.0` for the spectral decision alone. For strongly varying or non-stationary background noise, enable `adaptive=true` (`mode: 'adaptive'`), which combines gain-normalized spectral-shape flatness, 3-frame coherent whitened periodicity anchors, local subband noise-floor tracking and speech-anchored intensity gating.
- **Change gender** uses asymmetric, pulse-limited Hann grains, additive overlap, Praat's MT19937-64 randomized 8–12 ms unvoiced hops (deterministic default `seed=5489`, configurable via `seed`), and depth-10 sinc resampling. The engine extends a final voiced pulse across a missing analysis margin and rounds the requested output length once.
- **Formant poles**: only the 50 Hz DC/Nyquist safety margins are applied; poles outside the unit circle are reflected back in (Praat's `Roots_fixIntoUnitCircle`).
- **Frames**: analyzers use Praat's `Sampled_shortTermAnalysis` — `floor((duration - window) / dt) + 1` frames fitted symmetrically, first frame at `mid - 0.5 * n * dt + 0.5 * dt`.
- **Spectrogram** (`To Spectrogram...`): Gaussian window spanning `2 * window_length` with Praat's exact `(exp(-48 p^2) - exp(-12)) / (1 - exp(-12))` shape, 8x oversampling limits, frequency steps snapped to whole FFT bins, band power `sum |X_k|^2 / sum w^2 / bin_width` in Pa²/Hz, and first band centred at `0.5 * (df - fft_bin_width)`.
- **PowerCepstrogram and CPPS** use a sample rate of twice the requested maximum frequency. The Praat 7 defaults subtract an exponential-decay trend before smoothing over 20 ms in time and 0.5 ms in quefrency. The trend is fitted again after smoothing. Select `robust_slow` (Theil–Sen, default), `robust` (Siegel) or `least_squares`. Theil–Sen here uses deterministic slope selection. Praat 7.0 can return different values on repeated runs over the full 1–50 ms fit interval. The reference tests use an exhaustive 1–2 ms fit for Theil–Sen and the full interval for least squares.
- **Mel and MFCC** use `2595 * log10(1 + f / 700)` for filter placement, triangles linear in Hz, and unnormalized DCT-II including the sum of channel levels as `c0`. Recompute stored coefficients before comparing with versions through v0.5.0. The standalone `hz_to_mel` conversion retains its original scale.
- **Resampling** for Burg and the power cepstrogram uses a Fourier cutoff before downsampling, a centred grid and depth-50 sinc interpolation. The general-purpose polyphase resampler keeps its Kaiser window.
- **Shimmer** uses pulse-centred Hann-weighted RMS amplitudes. The left and right half widths are 0.2 times the respective neighbouring periods.
- **Cross-correlation pitch, HNR & Voice Report** — `pitch_cc` uses a one-period template with `FCC_NORMAL` (SINC70). `harmonicity_cc` uses `FCC_ACCURATE` (SINC700) and defaults to one period. `harmonicity_ac` uses Praat's 4.5-effective / 9.0-physical Gaussian window. `point_process_cc`, `jitter`, `shimmer`, and `voice_breaks` compute local/RAP/PPQ5/DDP jitter, local/dB/APQ3/APQ5/APQ11/DDA shimmer, locally unvoiced frame fraction, voice break count, and degree of voice breaks.
- **TD-PSOLA Manipulation**: piecewise-linear `DurationTier` time-warp integration + pitch-synchronous 2-period Hanning overlap-add over voiced pulse runs and 5 ms COLA Hanning synthesis over unvoiced spans.

## Accuracy & Browser Benchmark

CI compares the SDK with [frozen Praat 6.1.38 outputs](npm/test/fixtures/) for AC/CC pitch, voicing, HNR, intensity, Burg F1 and bandwidth, spectrogram power and spectral centroid. After building the SDK, run `npm --prefix npm run test:praat` for these checks alone. [The tests](npm/test/praat.test.mjs) specify tolerances in physical units. To deliberately update the reference, run `python3 npm/scripts/generate-praat-reference.py` with Python 3.12, NumPy 2.3.5 and praat-parselmouth 0.4.7 and review the changes. Routine tests need no Python installation.

[Extended Praat 7.0 checkpoints](npm/test/fixtures/praat7-features.json) cover Burg LPC, complex spectrum, signed cepstrum, FormantPath F/B, stress, middle-track F1 and bandwidth, two full paths, silence and LTSF boundaries, and Change gender length, voiced RMS and median pitch. Regenerate with `praat --utf8 --run npm/scripts/praat7-features.praat > npm/test/fixtures/praat7-features.json`.

[Praat 7.0 fixtures](npm/test/fixtures/praat7.json) also cover all detected Burg frequencies and bandwidths at default settings, six shimmer measures, CPPS fits and every MFCC coefficient on the test clips. To regenerate with Praat 7.0, run `praat --utf8 --run npm/scripts/praat7.praat > npm/test/fixtures/praat7.json` from the repository root. Keep the two signed little-endian PCM files unchanged.

After `npm --prefix npm ci` and `npm --prefix npm run build`, run `node npm/node_modules/playwright/cli.js install chromium firefox webkit` once, then `npm --prefix npm run test:browser`. CI runs the real SDK, Web Audio, workers and AudioWorklet in each engine. See [joining long recordings](npm/README.md#joining-long-recordings) for frame counts, overlap and the bounded resampling policy.

### Native CLI vs Praat 7.0 (Windows x64, 5.0 s / 16 kHz WAV)

The comparison below predates native pitch parallelism. See the [updated pitch timings and thread settings](cmd/ngan/README.md#native-pitch-parallelism) for the latest measurements.

Comparing the compiled native CLI (`ngan.exe`, ~1.1 MB, MSVC `/O2`) against native **Praat 7.0** on an identical 5.0 s 16 kHz mono WAV (80,000 samples, two 0.3 s unvoiced breaks):

- **End-to-end CLI wall-clock** (startup + WAV decode + analysis + output, interleaved medians of 5 runs): `ngan.exe` beats `Praat.exe --run` on **14 of 15 commands** (**1.88×–7.18× faster**), aided by ~21 ms startup+load vs ~82 ms for Praat.
- **In-process pure compute** (`ngan` `@bench.monotonic_clock` vs Praat `stopwatch`): `ngan` native outperforms Praat 7.0 C++ on `BarkSpectrogram` (**21.1×**), `MFCC` (**2.35×**), `MelSpectrogram` (**2.28×**), `Intensity` (**1.52×**), and `Formant (burg)` (**1.09×**). Full tables live in [`cmd/ngan/README.md`](cmd/ngan/README.md#performance-vs-praat-70).

### Historical v0.5.0 results

The following measurements predate the Praat 7 changes above. End-to-end verification in **Headless Microsoft Edge 159 (V8 WasmGC + 128-bit Wasm SIMD)** passed **13/13** browser checks: all 7 frozen Praat 6.1.38 fixture parity tests in-browser, Web Audio `decodeAudio()` (mono + 44.1 kHz stereo → 16 kHz resampling), `NganEngine.analyze()` intermediate reuse, `createNganWorkerPool()` recording-wide symmetric chunk alignment + cross-boundary voice break counting + capped linear-power matrix merging + `retainChunks: false` + `streamLongAudio()` + `AbortSignal`, isolated concurrent `NganStreamSession`s + ring-buffer wraparound, `AudioWorkletProcessor` (48 kHz → 16 kHz → `NganStreamSession` end-to-end in `OfflineAudioContext`), and 500-interval `TextGrid` segment summarization.

Below are direct side-by-side measurements of `@wrinh/ngan` v0.5.0 (`223.77 KiB` / `229,138 B` `ngan.wasm`, compiled with `moonbitlang/core/simd` `f64x2` vectorization, linear-memory WASM staging, per-session workspace reuse, and Worker Pool) in **Headless Microsoft Edge 159 (V8 WasmGC + SIMD)** against **Praat 7.0** native C++ on identical 16 kHz mono WAV signals (`speech_5s.wav` = 5.0 s multi-segment voiced audio with two 0.3 s unvoiced breaks; `long_30s.wav` = 30.0 s tiled signal):

- **Cold load & compile (`ngan.wasm`)**: `createNgan()` cold load + init `6.40 ms` (`compileOnlyMs: 2.00 ms`); `createNganWorker()` `30.30 ms`, `createNganWorkerPool({ poolSize: 4 })` `30.20 ms`.
- **30 s Worker Pool chunked `analyzeLongAudio`** (`10 s` chunks, `0.5 s` overlap, Intensity + Pitch AC + Formants + `onProgress`): median `57.90 ms` with `poolSize: 4` (**RTF 0.00193**, **518.1× faster than real time**), and `55.80 ms` with `retainChunks: false` (**RTF 0.00186**, **537.6× faster than real time**).
- **Combined multi-analysis intermediate reuse (`NganEngine.analyze()` on `speech_5s.wav`, 8 analyzers: Pitch + HNR + VoiceReport + Formants + CPPS + Mel + Bark + MFCC)**: `327.60 ms` vs `396.00 ms` separate calls (**1.21× faster**, 7 cache hits, identical outputs).
- **Streaming & dense TextGrid (`speech_5s.wav`)**: `createStreamSession()` (Pitch + Formants + Intensity per 20 ms hop) runs in `0.246 ms/frame` (**~81× faster than real-time hop budget**); 500-interval `analyzeTextGridSegments()` completes in `26.50 ms` median (full analysis + binary-search interval summarization with 20%–50%–80% trajectories).

### `speech_5s.wav` (5.0 s, 16 kHz, 80,000 samples) — Timing & Numerical Parity

| Command / Method | `ngan` Median (ms) | Praat 7.0 Mean (ms) | `ngan` Result | Praat 7.0 Result | Difference |
| --- | ---: | ---: | --- | --- | --- |
| `To Intensity...` | `1.20` | `1.54` | 618 frames, `77.1978 dB` (**1.28× faster than Praat**) | 618 frames, `77.1978 dB` | `+0.00001 dB` |
| `To Pitch (ac)...` | `8.50` | `3.30` | 439/497 voiced, `194.9926 Hz` | 439/497 voiced, `194.9926 Hz` | `+0.000001 Hz` |
| `To Pitch (cc)...` | `25.00` | `12.12` | 1311/1493 voiced, `194.9727 Hz` | 1311/1493 voiced, `194.9727 Hz` | `0.000000 Hz` |
| `To Pitch (filtered ac)...` | `12.70` | `7.24` | 290/330 voiced, `194.9814 Hz` | 290/330 voiced, `194.9814 Hz` | `-0.000004 Hz` |
| `To Formant (burg)...` | `8.70` | `21.96` | 793 frames, F1 `716.62` / F2 `1578.02 Hz` (**2.52× faster than Praat**) | 793 frames, F1 `725.78` / F2 `1596.13 Hz` | `-9.16` / `-18.11 Hz` |
| `To Spectrogram...` | `4.90` | `2.18` | `2496 × 160` (zero-JSON FFI) | `2496` frames | exact frame grid |
| `To Harmonicity (ac)...` | `45.70` | `25.82` | 431/489 defined, `19.9046 dB` | 431/489 defined, `19.9046 dB` | `+0.000001 dB` |
| `Voice report...` | `56.30` | `19.96` | 2 breaks (`12.240%`), jitter `0.564%`, shimmer `1.413%` | 2 breaks (`12.351%`), jitter `0.564%`, shimmer `1.973%` | breaks & jitter exact, shimmer `-0.56%` |
| `To PowerCepstrogram` + `Get CPPS` | `277.10` | `964.88` | `19.639 dB` (**3.48× faster than Praat**) | `19.805 dB` | `-0.166 dB` |
| `To MelSpectrogram...` | `2.70` | `13.92` | `994 × 15` (**5.16× faster than Praat**) | `994` frames | exact frame grid |
| `To BarkSpectrogram...` | `3.50` | `104.11` | `994 × 22` (**29.75× faster than Praat**) | `994` frames | exact frame grid |
| `To MFCC...` | `2.80` | `12.04` | `994` frames (**4.30× faster than Praat**) | `994` frames (Praat DCT scaling) | exact frame grid |
| `To Manipulation` + OLA (`+4 st`) | `11.50` | `11.21` | `5.000 s`, F0 `245.662 Hz` | `5.000 s`, F0 `245.676 Hz` | `-0.015 Hz` (`0.006%`) |

*(Note: `ngan` v0.5.0 beats native C++ Praat 7.0 on Intensity, Formants, CPPS, MelSpectrogram, BarkSpectrogram, and MFCC — and matches Praat on TD-PSOLA — in single-threaded Edge WasmGC + SIMD; `VoiceReport` runs `Pitch` + `PointProcess` + `Harmonicity` together; `MFCC` uses orthonormal `sqrt(1/N)` / `sqrt(2/N)` DCT-II scaling.)*

### `@wrinh/ngan` vs `praat-wasm` v6.4.6200 (Headless Edge 159)

Direct head-to-head browser comparison against `praat-wasm` (Emscripten C++ build of Praat) on the same Edge 159 engine:

- **Artifact & Cold Startup**:
  - **WASM size**: `ngan.wasm` `229,138 B` (`223.77 KiB`) vs `praat.wasm` `24,665,614 B` (`23.52 MiB`) (**107.6× smaller**).
  - **Local cold load + init**: `ngan` `6.40 ms` vs `praat-wasm` `158.50 ms` (**24.8× faster startup**); `createNganWorker()` / `createNganWorkerPool({ poolSize: 4 })` initializes in `30.20–30.30 ms`.

| Operation (`speech_5s.wav`, 5.0 s / 16 kHz) | `ngan` Median (ms) | `praat-wasm` Median (ms) | Speedup (`praat-wasm / ngan`) |
| --- | ---: | ---: | ---: |
| `To Intensity...` | `1.20` | `29.80` | **24.83× faster** |
| `To Pitch (ac)...` | `8.50` | `24.70` | **2.91× faster** |
| `To Pitch (cc)...` | `25.00` | `1099.90` | **44.00× faster** |
| `To Pitch (filtered ac)...` | `12.70` | `28.60` | **2.25× faster** |
| `To Formant (burg)...` | `8.70` | `263.20` | **30.25× faster** |
| `To Spectrogram...` | `4.90` | `37.10` | **7.57× faster** |
| `To Harmonicity (ac)...` | `45.70` | `187.00` | **4.09× faster** |
| `Voice report...` | `56.30` | `1297.20` | **23.04× faster** |
| `To PowerCepstrogram` + `Get CPPS` | `277.10` | `13,178.15` | **47.56× faster** |
| `To MelSpectrogram...` | `2.70` | `80.00` | **29.63× faster** |
| `To BarkSpectrogram...` | `3.50` | `310.60` | **88.74× faster** |
| `To MFCC...` | `2.80` | `105.20` | **37.57× faster** |
| `To Manipulation` + OLA (`+4 st`) | `11.50` | `157.40` | **13.69× faster** |

## License

**GPL-3.0-or-later** — see [LICENSE](LICENSE).

ngan's analysis modules (`analysis/*.mbt` and the window formulas in `dsp/window.mbt`) are derived from Praat's GPL-licensed C++ sources, so ngan is a derivative work of Praat and inherits the GPL. Everything else is distributed under the same license for simplicity. ngan is not affiliated with or endorsed by the Praat project; Praat is (c) Paul Boersma and David Weenink, see <https://www.fon.hum.uva.nl/praat/>.
