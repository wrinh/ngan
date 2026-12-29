# @wrinh/ngan

[English](README.md) · [中文文档](https://github.com/wrinh/ngan/blob/main/README.zh-CN.md)

[![npm version](https://img.shields.io/npm/v/@wrinh/ngan.svg?logo=npm)](https://www.npmjs.com/package/@wrinh/ngan)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](https://github.com/wrinh/ngan/blob/main/LICENSE)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen.svg)](https://github.com/wrinh/ngan/blob/main/npm/package.json)

Praat-compatible acoustic analysis & TD-PSOLA synthesis engine (`To Intensity...`, `To Pitch (ac/cc/filtered ac)...`, `To Formant (burg)...`, `Formant: Track...`, `To Spectrogram...`, `To MelSpectrogram...`, `To BarkSpectrogram...`, `To MFCC...`, `To PowerCepstrogram...`, `Get CPPS...`, `To Harmonicity...`, jitter/shimmer & voice breaks, LTAS, `.TextGrid` segment summarization, and TD-PSOLA `Manipulation`) compiled from pure [MoonBit](https://www.moonbitlang.com/) to **WebAssembly GC** (zero external runtime dependencies).

Includes out-of-the-box TypeScript types, a **Web Worker Pool** (`createNganWorkerPool` / `createNganWorker`), **automatic intermediate result reuse** across combined analyses (`analyze` / `analyzeAll` / `analyzeLongAudio`), **overlap-save chunked & streaming long-audio analysis** (`analyzeLongAudio` / `streamLongAudio` + `onProgress`), a Web Audio API decoding/resampling bridge (`decodeAudio`), and real-time microphone streaming powered by an `AudioWorklet` + WASM-side O(1) circular ring buffer.

> **Browser / Runtime requirements**: WebAssembly GC + standard 128-bit WebAssembly SIMD (`f64x2`) + `wasm:js-string` builtins (Chrome 130+, Firefox 134+, Safari 18.4+, or Node.js 22+).

## Installation

```bash
npm install @wrinh/ngan
```

## Quick Start (Batch & Web Audio File Decoding)

```ts
import { createNgan, decodeAudio, spectrogramToDbMatrix } from '@wrinh/ngan';

const ngan = await createNgan();

// Decode & resample any browser File / Blob / ArrayBuffer to 16 kHz mono via Web Audio API
const { samples, sampleRate } = await decodeAudio(file, {
  targetSampleRate: 16000,
});

const result = ngan.analyzeAll(samples, sampleRate, {
  pitch: { pitchFloor: 50, pitchCeiling: 800, method: 'filtered_ac' },
  formants: { maxNumFormants: 5, maxFormantFreq: 5500, track: true },
  spectrogram: true,
});

console.log('Pitch frames:', result.pitch.frames);
console.log('Formant frames:', result.formants.frames);

if (result.spectrogram) {
  const dbGrid = spectrogramToDbMatrix(result.spectrogram, -60);
  console.log('Spectrogram bands x frames:', dbGrid.length);
}
```

## Worker Pool, Intermediate Reuse & Long-Audio Chunked Analysis (`createNganWorkerPool` / `createNganWorker`)

Offload heavy acoustic analysis or multi-minute / multi-hour recordings onto a **Worker Pool** (compiles the WasmGC module once and shares it across workers, executes chunks and independent analysis groups in parallel, and automatically reuses intermediate results within dependent groups such as `pitch + harmonicity + voiceReport`, `formants + cpps`, and `melSpectrogram + barkSpectrogram + mfcc`):

```ts
import { createNganWorkerPool } from '@wrinh/ngan';

// Spawns up to 4 workers by default (or set poolSize explicitly);
// createNganWorker() is also backed by the same Worker Pool.
const pool = await createNganWorkerPool({ poolSize: 4 });
const controller = new AbortController();

// 1. Selective multi-analysis with automatic intermediate reuse & dependency-aware parallelism
const combined = await pool.analyze(samples, sampleRate, {
  pitch: { pitchFloor: 75, pitchCeiling: 600 },
  harmonicity: { minPitch: 75 },
  voiceReport: { pitchFloor: 75, pitchCeiling: 600 }, // reuses pitch & HNR
  formants: { maxFormantFreq: 5000 },
  cpps: { maximumFrequency: 5000 }, // shares resampling + pre-emphasis with formants
  melSpectrogram: true,
  barkSpectrogram: true, // shares single STFT pass with Mel
  mfcc: { numberOfCoefficients: 12 }, // reuses MelSpectrogram
});

// 2. Parallel overlap-save chunked analysis with progress callbacks and stitched tiers
const analysis = await pool.analyzeLongAudio(longSamples, sampleRate, {
  chunkDurationSeconds: 20,
  overlapDurationSeconds: 0.5,
  retainChunks: false, // Keep only the merged result after each onChunk callback
  pitch: { method: 'filtered_ac' },
  formants: { maxFormantFreq: 5000, track: true },
  cpps: { maximumFrequency: 5000 },
  melSpectrogram: true,
  mfcc: { numberOfCoefficients: 12 },
  signal: controller.signal,
  onProgress(p) {
    console.log(
      `${p.percent.toFixed(1)}% (${p.chunkIndex + 1}/${p.totalChunks}) · ` +
        `ETA ${(p.estimatedRemainingMs / 1000).toFixed(1)}s`,
    );
  },
  onChunk(chunk) {
    console.log(`Chunk [${chunk.startTime}s..${chunk.endTime}s] ready`);
  },
});

// 3. Stream chunks in strict ascending order while workers compute ahead in parallel
for await (const chunk of pool.streamLongAudio(longSamples, sampleRate, {
  chunkDurationSeconds: 10,
  spectrogram: true,
})) {
  renderChunk(chunk);
}

// Concurrent single-call RPCs fan out across idle pool workers:
const [cpps, shifted] = await Promise.all([
  pool.analyzeCpps(samples, sampleRate),
  pool.manipulatePsola(samples, sampleRate, {
    pitchShiftSemitones: 3,
    durationFactor: 1.15,
  }),
]);

await pool.terminate();
```

`analyze()`, `analyzeLongAudio()`, and `streamLongAudio()` are also available directly on `NganEngine` (with automatic WASM-side intermediate result caching across `analyzeActive*` calls on the active sample buffer).

### Joining long recordings

If you supply `wasmSource`, update the WASM binary together with the SDK. The `begin_chunk` export enables recording-wide frame alignment.

- By default, `analyzeLongAudio` returns both `chunks` and the merged tiers. Set `retainChunks: false` to write each matrix directly into the merged output and return `chunks: []`. `totalChunks`, `onChunk` and `onProgress` still work. Avoid saving chunk references in your callback to let their matrices be collected. With `mergeResults: false` the SDK always returns the chunks.
- Frame times follow the symmetric Praat grid for the whole recording. The SDK extends `overlapDurationSeconds` when a window or resampling filter needs more samples. Each frame belongs to one chunk.
- `maxTimeColumns` limits the entire spectrogram, Mel/Bark spectrogram or power cepstrogram. A column can span several chunks. For streaming, pass the complete chunks in order to `mergeChunkAnalyses(chunks, sampleRate, durationSeconds)` to finish partial columns using their `columnEdges` sums. All averages use linear power.
- Keep `voiceTotals`, `firstPulsePeriod` and `cppCount` when merging saved chunks. Pitch and HNR use their own valid frame counts. Jitter and shimmer pool eligible observations before normalization. CPPS weights native frames before the column cap. Older binaries and saved chunks without counts fall back to duration weighting.
- For Burg and CPPS, inputs up to 1,046,576 samples share whole-recording downsampling per target rate. Longer recordings use an FFT per padded slice to bound memory. Slice-local filtering and pulse tracking can cause differences from a single pass.
- The merged voice report counts breaks between consecutive pulses, including gaps across chunks. The spectral centroid uses the integrated FFT weights from each core, excluding overlap. Separate FFTs can give slightly different results from one full-length FFT.

## CPPS, MFCC, Mel/Bark Spectrograms, Voice Report & TD-PSOLA

```ts
// Praat 7 defaults. Use { fitMethod: 'least_squares' } for a faster linear fit.
const { cppsDb } = ngan.analyzeCpps(samples, sampleRate);

// Mel / Bark filter-bank spectrograms and MFCC
const melSpec = ngan.analyzeMelSpectrogram(samples, sampleRate);
const barkSpec = ngan.analyzeBarkSpectrogram(samples, sampleRate);
const mfcc = ngan.analyzeMfcc(samples, sampleRate, { numberOfCoefficients: 12 });

// Full Praat Voice Report (jitter, shimmer, HNR, unvoiced fraction, voice breaks)
const voice = ngan.analyzeVoiceReport(samples, sampleRate);
console.log(
  voice.fractionLocallyUnvoiced,
  voice.numberOfVoiceBreaks,
  voice.degreeOfVoiceBreaks,
);

// TD-PSOLA pitch & duration manipulation
const manipulated = ngan.manipulatePsola(samples, sampleRate, {
  pitchPoints: [
    { time: 0.0, frequency: 180 },
    { time: 0.5, frequency: 240 },
  ],
  durationFactor: 1.25,
});
```

Praat 7 CPPS defaults to `fitMethod: 'robust_slow'` (Theil–Sen), `lineType: 'exponential_decay'`, a 1–50 ms fit range and parabolic peak interpolation. The SDK uses deterministic slope selection. Native Praat 7.0 results can vary on repeated full-range fits. Use `'robust'` for Siegel or `'least_squares'` for OLS. For comparisons, match the fit, smoothing windows and tilt subtraction in both tools.

MFCC now uses Praat's Mel filter bank and unnormalized DCT-II. Shimmer uses pulse-centred Hann-weighted RMS amplitudes. Recompute features saved by v0.5.0 or earlier before comparing values.

## Real-Time Microphone Streaming (`AudioWorklet` + Ring Buffer)

```ts
const mic = await ngan.startMicrophoneStream({
  sampleRate: 16000,
  historyDurationSeconds: 5.0,
  windowDurationSeconds: 0.08,
  hopDurationSeconds: 0.025,
  onFrame(frame) {
    console.log(
      `t=${frame.time.toFixed(2)}s`,
      `F0=${frame.pitch.frequency?.toFixed(1) ?? '--'} Hz`,
      `F1=${frame.formants[0]?.frequency.toFixed(0) ?? '--'} Hz`,
      `dB=${frame.intensityDb?.toFixed(1) ?? '--'}`,
    );
  },
});

const snapshot = mic.session.analyzeRecentHistory(3.0, { spectrogram: true });
await mic.stop();
```

Sessions created with `createNgan()` or `loadNganWasm()` reuse the compiled module, each with its own WASM instance, audio history and analysis buffers. For a manually instantiated WASM module, use one active session per instance.

## Browser tests

From the repository root, build the SDK, install the test browsers with `node npm/node_modules/playwright/cli.js install chromium firefox webkit`, then run `npm --prefix npm run test:browser`. Set `NGAN_BROWSER` to one engine name for a single run. Tests serve local build outputs on loopback and exercise WASM, Worker Pool, decoding and AudioWorklet. Windows WebKit builds without Web Audio skip the two audio tests. Linux CI requires them.

For repeatable Node/WASM timings, run `npm --prefix npm run bench` after building. To interleave a second build, append `-- /absolute/path/to/previous/dist/index.js`. Both builds analyze the same five-second synthetic waveform. The default CPPS and Burg algorithms changed after v0.5.0, so compare matching algorithms when assessing optimization work. Browser tests also report warm combined timings on the 512 ms reference clip.

## Historical v0.5.0 browser performance (Microsoft Edge 159, V8 WasmGC + SIMD)

Measured for v0.5.0 on 5.0 s / 16 kHz mono speech (`speech_5s.wav`, `ngan.wasm` = `223.77 KiB` vs `praat-wasm` = `23.52 MiB`, **107.6× smaller**), with **13/13** end-to-end browser verification checks passing (including all 7 frozen Praat 6.1.38 fixture parity tests, Web Audio `decodeAudio()`, `AudioWorkletProcessor`, isolated concurrent stream sessions, Worker Pool chunk alignment, and `retainChunks: false`):

- **Cold load + init**: `6.40 ms` (`compileOnlyMs: 2.00 ms`) vs `praat-wasm` `158.50 ms` (**24.8× faster**).
- **30 s Worker Pool `analyzeLongAudio`** (Intensity + Pitch AC + Formants): `57.90 ms` (`55.80 ms` with `retainChunks: false`, **518.1×–537.6× faster than real time**, RTF `0.00186–0.00193`).
- **Combined 8-analyzer `analyze()` reuse**: `327.60 ms` vs `396.00 ms` separate calls (**1.21× faster**, 7 cache hits).
- **Streaming & dense TextGrid**: `createStreamSession()` `0.246 ms/frame` (Pitch + Formants + Intensity per 20 ms hop); 500-interval `analyzeTextGridSegments()` `26.50 ms` median.
- **Single-threaded speed vs `praat-wasm` v6.4.6200**: **2.25×–88.74× faster** across all 13 analyzers (`Intensity` `1.20 ms`, `Pitch AC` `8.50 ms`, `Formants` `8.70 ms`, `Spectrogram` `4.90 ms`, `MFCC` `2.80 ms`, `TD-PSOLA` `11.50 ms`).

## License

**GPL-3.0-or-later** — derived from Praat's GPL-licensed sources.
