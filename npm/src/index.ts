// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import {
  analyzeLongAudio as runLongAudio,
  streamLongAudio as runStreamLongAudio,
} from './chunked.js';
import { loadNganWasm } from './loader.js';
import { NganStreamSession, startMicrophoneStream } from './stream.js';
import type {
  Cepstrum,
  ChangeGenderOptions,
  DtwOptions,
  DtwResult,
  FormantPath,
  FormantPathOptions,
  Lpc,
  LpcOptions,
  SilenceOptions,
  SilenceResult,
  SpeechActivityOptions,
  SpeechActivityResult,
  Spectrum,
  TextGridBatchResult,
  TextGridInput,
  ToneContour,
  ToneOptions,
  AcousticAnalysis,
  AnalyzeAllOptions,
  AudioChunkAnalysisResult,
  CppsAnalysis,
  CppsOptions,
  FilterBankMatrix,
  FilterBankSpectrogramOptions,
  FormantOptions,
  FormantTier,
  HarmonicityOptions,
  HarmonicityTier,
  IntensityOptions,
  IntensityTier,
  LongAudioAnalysisOptions,
  LongAudioAnalysisResult,
  MfccOptions,
  MfccResult,
  MicrophoneStreamHandle,
  MicrophoneStreamOptions,
  MultiAnalysisOptions,
  MultiAnalysisResult,
  NganInitOptions,
  NganWasmExports,
  PitchOptions,
  PitchTier,
  PsolaOptions,
  SampleArray,
  SegmentSummary,
  SpectralAnalysis,
  SpectralOptions,
  Spectrogram,
  SpectrogramOptions,
  StreamSessionOptions,
  TextGridAnalysisOptions,
  VoiceReport,
  VoiceReportOptions,
  VoiceTotals,
} from './types.js';

export * from './types.js';
export * from './scales.js';
export { loadNganWasm, compileNganWasmModule } from './loader.js';
export { decodeAudio, extractMonoSamples, resampleSinc } from './audio.js';
export { Float64RingBuffer } from './ring-buffer.js';
export { NganStreamSession, startMicrophoneStream } from './stream.js';
export {
  NGAN_WORKLET_PROCESSOR_NAME,
  getWorkletProcessorSource,
  createWorkletModuleUrl,
} from './worklet-processor.js';
export {
  planAudioChunks,
  analyzeAudioChunk,
  analyzeAudioChunkSlice,
  mergeChunkAnalyses,
  streamLongAudio,
  analyzeLongAudio,
} from './chunked.js';
export {
  NganWorkerPool,
  NganWorkerClient,
  createNganWorkerPool,
  createNganWorker,
} from './worker.js';

function nonnegative(value: number): number {
  if (!Number.isFinite(value) || value < 0) throw new RangeError('Expected a finite nonnegative number.');
  return value;
}

function positive(value: number): number {
  if (nonnegative(value) === 0) throw new RangeError('Expected a positive number.');
  return value;
}

function integer(value: number, min: number, max = 0x7fffffff): number {
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new RangeError(`Expected an integer between ${min} and ${max}.`);
  }
  return value;
}

/**
 * High-level TypeScript wrapper around the `ngan` WebAssembly GC engine.
 */
export class NganEngine {
  readonly exports: NganWasmExports;
  private stagingPtr = -1;
  private stagingBytes = 0;
  private stagingBuf: ArrayBuffer | null = null;
  private stagingF64: Float64Array | null = null;
  private stagingF32: Float32Array | null = null;
  private stagingI32: Int32Array | null = null;
  private stagingUnavailable = false;

  constructor(exports: NganWasmExports) {
    this.exports = exports;
  }

  private ensureStaging(): boolean {
    if (this.stagingUnavailable) return false;
    const mem = this.exports.memory;
    if (
      !(mem instanceof WebAssembly.Memory) ||
      typeof this.exports.staging_init !== 'function' ||
      typeof this.exports.staging_byte_len !== 'function'
    ) {
      this.stagingUnavailable = true;
      return false;
    }
    if (this.stagingPtr < 0) {
      const ptr = this.exports.staging_init();
      const bytes = this.exports.staging_byte_len();
      if (ptr < 0 || bytes <= 0) {
        this.stagingUnavailable = true;
        return false;
      }
      this.stagingPtr = ptr;
      this.stagingBytes = bytes;
    }
    if (this.stagingBuf !== mem.buffer) {
      this.stagingBuf = mem.buffer;
      this.stagingF64 = new Float64Array(
        mem.buffer,
        this.stagingPtr,
        this.stagingBytes >> 3,
      );
      this.stagingF32 = new Float32Array(
        mem.buffer,
        this.stagingPtr,
        this.stagingBytes >> 2,
      );
      this.stagingI32 = new Int32Array(
        mem.buffer,
        this.stagingPtr,
        this.stagingBytes >> 2,
      );
    }
    return true;
  }

  /**
   * Copy `samples` into the active WASM sample buffer (`state.samples`)
   * using the bulk linear-memory staging buffer when available (falling back
   * to per-sample `set_sample` for legacy WASM binaries).
   */
  writeSamples(samples: SampleArray): number {
    const len = samples.length;
    const allocated = this.exports.alloc_samples(len);
    if (allocated <= 0) return 0;

    if (
      this.ensureStaging() &&
      typeof this.exports.copy_samples_f64_from_staging === 'function'
    ) {
      if (
        samples instanceof Float32Array &&
        typeof this.exports.copy_samples_f32_from_staging === 'function'
      ) {
        const f32 = this.stagingF32!;
        const cap = f32.length;
        const copyFn = this.exports.copy_samples_f32_from_staging;
        for (let off = 0; off < allocated; off += cap) {
          const n = Math.min(cap, allocated - off);
          f32.set(samples.subarray(off, off + n));
          copyFn(off, n);
        }
        return allocated;
      }
      const f64 = this.stagingF64!;
      const cap = f64.length;
      const copyFn = this.exports.copy_samples_f64_from_staging;
      if (samples instanceof Float64Array) {
        for (let off = 0; off < allocated; off += cap) {
          const n = Math.min(cap, allocated - off);
          f64.set(samples.subarray(off, off + n));
          copyFn(off, n);
        }
        return allocated;
      }
      for (let off = 0; off < allocated; off += cap) {
        const n = Math.min(cap, allocated - off);
        for (let j = 0; j < n; j++) {
          f64[j] = samples[off + j] ?? 0;
        }
        copyFn(off, n);
      }
      return allocated;
    }

    for (let i = 0; i < allocated; i++) {
      this.exports.set_sample(i, samples[i] ?? 0);
    }
    return allocated;
  }

  /**
   * Bulk-push `samples[start..end)` into the WASM streaming ring buffer via
   * linear-memory staging (falling back to `ring_push` on older WASM binaries).
   */
  pushRingSamples(
    samples: SampleArray,
    start = 0,
    end = samples.length,
  ): number {
    const lo = Math.max(0, start);
    const hi = Math.min(samples.length, end);
    const count = hi - lo;
    if (count <= 0) return 0;

    if (
      this.ensureStaging() &&
      typeof this.exports.ring_push_f64_from_staging === 'function'
    ) {
      if (
        samples instanceof Float32Array &&
        typeof this.exports.ring_push_f32_from_staging === 'function'
      ) {
        const f32 = this.stagingF32!;
        const cap = f32.length;
        const pushFn = this.exports.ring_push_f32_from_staging;
        for (let off = lo; off < hi; off += cap) {
          const n = Math.min(cap, hi - off);
          f32.set(samples.subarray(off, off + n));
          pushFn(n);
        }
        return count;
      }
      const f64 = this.stagingF64!;
      const cap = f64.length;
      const pushFn = this.exports.ring_push_f64_from_staging;
      if (samples instanceof Float64Array) {
        for (let off = lo; off < hi; off += cap) {
          const n = Math.min(cap, hi - off);
          f64.set(samples.subarray(off, off + n));
          pushFn(n);
        }
        return count;
      }
      for (let off = lo; off < hi; off += cap) {
        const n = Math.min(cap, hi - off);
        for (let j = 0; j < n; j++) {
          f64[j] = samples[off + j] ?? 0;
        }
        pushFn(n);
      }
      return count;
    }

    const pushOne = this.exports.ring_push;
    for (let i = lo; i < hi; i++) {
      pushOne(samples[i] ?? 0);
    }
    return count;
  }

  private hasMatrixReadout(): boolean {
    return (
      typeof this.exports.out_matrix_len === 'function' &&
      typeof this.exports.get_out_matrix === 'function'
    );
  }

  private hasI32Readout(): boolean {
    return (
      typeof this.exports.out_i32_len === 'function' &&
      typeof this.exports.get_out_i32 === 'function'
    );
  }

  private readOutMatrixF64(): Float64Array {
    const len = this.exports.out_matrix_len();
    const out = new Float64Array(len);
    if (len <= 0) return out;
    if (
      this.ensureStaging() &&
      typeof this.exports.copy_out_matrix_f64_to_staging === 'function'
    ) {
      const f64 = this.stagingF64!;
      const cap = f64.length;
      const copyFn = this.exports.copy_out_matrix_f64_to_staging;
      for (let off = 0; off < len; off += cap) {
        const n = copyFn(off, Math.min(cap, len - off));
        out.set(f64.subarray(0, n), off);
      }
      return out;
    }
    const get = this.exports.get_out_matrix;
    for (let i = 0; i < len; i++) {
      out[i] = get(i);
    }
    return out;
  }

  private readOutSamplesF64(len: number): Float64Array {
    const out = new Float64Array(len);
    if (len <= 0) return out;
    if (
      this.ensureStaging() &&
      typeof this.exports.copy_out_samples_f64_to_staging === 'function'
    ) {
      const f64 = this.stagingF64!;
      const cap = f64.length;
      const copyFn = this.exports.copy_out_samples_f64_to_staging;
      for (let off = 0; off < len; off += cap) {
        const n = copyFn(off, Math.min(cap, len - off));
        out.set(f64.subarray(0, n), off);
      }
      return out;
    }
    const get = this.exports.get_out_sample;
    for (let i = 0; i < len; i++) {
      out[i] = get(i);
    }
    return out;
  }

  private readOutI32(): Int32Array {
    const len = this.exports.out_i32_len();
    const out = new Int32Array(len);
    if (len <= 0) return out;
    if (
      this.ensureStaging() &&
      typeof this.exports.copy_out_i32_to_staging === 'function'
    ) {
      const i32 = this.stagingI32!;
      const cap = i32.length;
      const copyFn = this.exports.copy_out_i32_to_staging;
      for (let off = 0; off < len; off += cap) {
        const n = copyFn(off, Math.min(cap, len - off));
        out.set(i32.subarray(0, n), off);
      }
      return out;
    }
    const get = this.exports.get_out_i32;
    for (let i = 0; i < len; i++) {
      out[i] = get(i);
    }
    return out;
  }

  /** Praat `To Intensity...` on the active WASM sample buffer. */
  analyzeActiveIntensity(
    sampleRate: number,
    options: IntensityOptions = {},
  ): IntensityTier {
    const minPitch = options.minPitch ?? 100.0;
    const timeStep = options.timeStep ?? 0.0;
    const subtractMean = options.subtractMean === false ? 0 : 1;
    if (
      typeof this.exports.analyze_intensity_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_intensity_flat_json(
          sampleRate,
          minPitch,
          timeStep,
          subtractMean,
        ),
      ) as { t1: number; dt: number; len: number };
      const raw = this.readOutMatrixF64();
      const values = new Array<number>(raw.length);
      for (let i = 0; i < raw.length; i++) {
        values[i] = raw[i]!;
      }
      return { t1: meta.t1, dt: meta.dt, values };
    }
    const json = this.exports.analyze_intensity_json(
      sampleRate,
      minPitch,
      timeStep,
      subtractMean,
    );
    return JSON.parse(json) as IntensityTier;
  }

  /** Praat `To Intensity...`. */
  analyzeIntensity(
    samples: SampleArray,
    sampleRate: number,
    options: IntensityOptions = {},
  ): IntensityTier {
    this.writeSamples(samples);
    return this.analyzeActiveIntensity(sampleRate, options);
  }

  private unpackFlatPitch(metaJson: string): PitchTier {
    const meta = JSON.parse(metaJson) as { t1: number; dt: number; n: number };
    const raw = this.readOutMatrixF64();
    const n = meta.n;
    const frames = new Array<{
      time: number;
      frequency: number | null;
      strength: number;
    }>(n);
    const { t1, dt } = meta;
    for (let i = 0; i < n; i++) {
      const f = raw[i * 2]!;
      frames[i] = {
        time: t1 + i * dt,
        frequency: Number.isNaN(f) ? null : f,
        strength: raw[i * 2 + 1]!,
      };
    }
    return { t1, dt, frames };
  }

  /** Praat `To Pitch (ac/cc/filtered ac)...` on the active WASM sample buffer. */
  analyzeActivePitch(
    sampleRate: number,
    options: PitchOptions = {},
  ): PitchTier {
    if (options.method === 'filtered_ac') {
      const timeStep = options.timeStep ?? 0.0;
      const pitchFloor = options.pitchFloor ?? 50.0;
      const pitchCeiling = options.pitchCeiling ?? 800.0;
      const maxCandidates = options.maxCandidates ?? 15;
      const veryAccurate = options.veryAccurate ? 1 : 0;
      const attenuationAtTop = options.attenuationAtTop ?? 0.03;
      const voicingThreshold = options.voicingThreshold ?? 0.5;
      const silenceThreshold = options.silenceThreshold ?? 0.09;
      const octaveCost = options.octaveCost ?? 0.055;
      const octaveJumpCost = options.octaveJumpCost ?? 0.35;
      const voicedUnvoicedCost = options.voicedUnvoicedCost ?? 0.14;
      if (
        typeof this.exports.analyze_pitch_filtered_ac_flat_json === 'function' &&
        this.hasMatrixReadout()
      ) {
        return this.unpackFlatPitch(
          this.exports.analyze_pitch_filtered_ac_flat_json(
            sampleRate,
            timeStep,
            pitchFloor,
            pitchCeiling,
            maxCandidates,
            veryAccurate,
            attenuationAtTop,
            voicingThreshold,
            silenceThreshold,
            octaveCost,
            octaveJumpCost,
            voicedUnvoicedCost,
          ),
        );
      }
      const json = this.exports.analyze_pitch_filtered_ac_json(
        sampleRate,
        timeStep,
        pitchFloor,
        pitchCeiling,
        maxCandidates,
        veryAccurate,
        attenuationAtTop,
        voicingThreshold,
        silenceThreshold,
        octaveCost,
        octaveJumpCost,
        voicedUnvoicedCost,
      );
      return JSON.parse(json) as PitchTier;
    }
    const timeStep = options.timeStep ?? 0.0;
    const pitchFloor = options.pitchFloor ?? 75.0;
    const pitchCeiling = options.pitchCeiling ?? 600.0;
    const maxCandidates = options.maxCandidates ?? 15;
    const voicingThreshold = options.voicingThreshold ?? 0.45;
    const silenceThreshold = options.silenceThreshold ?? 0.03;
    const octaveCost = options.octaveCost ?? 0.01;
    const octaveJumpCost = options.octaveJumpCost ?? 0.35;
    const voicedUnvoicedCost = options.voicedUnvoicedCost ?? 0.14;
    const useCc = options.method === 'cc' ? 1 : 0;
    if (
      typeof this.exports.analyze_pitch_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      return this.unpackFlatPitch(
        this.exports.analyze_pitch_flat_json(
          sampleRate,
          timeStep,
          pitchFloor,
          pitchCeiling,
          maxCandidates,
          voicingThreshold,
          silenceThreshold,
          octaveCost,
          octaveJumpCost,
          voicedUnvoicedCost,
          useCc,
        ),
      );
    }
    const json = this.exports.analyze_pitch_json(
      sampleRate,
      timeStep,
      pitchFloor,
      pitchCeiling,
      maxCandidates,
      voicingThreshold,
      silenceThreshold,
      octaveCost,
      octaveJumpCost,
      voicedUnvoicedCost,
      useCc,
    );
    return JSON.parse(json) as PitchTier;
  }

  /** Praat `To Pitch (ac/cc)...`. */
  analyzePitch(
    samples: SampleArray,
    sampleRate: number,
    options: PitchOptions = {},
  ): PitchTier {
    this.writeSamples(samples);
    return this.analyzeActivePitch(sampleRate, options);
  }

  /** Praat `To Formant (burg)...` (plus optional `Formant: Track...`) on the active WASM sample buffer. */
  analyzeActiveFormants(
    sampleRate: number,
    options: FormantOptions = {},
  ): FormantTier {
    const timeStep = options.timeStep ?? 0.0;
    const maxNumFormants = options.maxNumFormants ?? 5;
    const maxFormantFreq = options.maxFormantFreq ?? 5500.0;
    const windowLength = options.windowLength ?? 0.025;
    const preEmphasisFrom = options.preEmphasisFrom ?? 50.0;
    const track = options.track ? 1 : 0;
    const numTracks = options.numTracks ?? 3;
    const refF1 = options.refF1 ?? 550.0;
    const refF2 = options.refF2 ?? 1650.0;
    const refF3 = options.refF3 ?? 2750.0;
    const refF4 = options.refF4 ?? 3850.0;
    const refF5 = options.refF5 ?? 4950.0;
    if (
      typeof this.exports.analyze_formants_flat_json === 'function' &&
      this.hasMatrixReadout() &&
      this.hasI32Readout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_formants_flat_json(
          sampleRate,
          timeStep,
          maxNumFormants,
          maxFormantFreq,
          windowLength,
          preEmphasisFrom,
          track,
          numTracks,
          refF1,
          refF2,
          refF3,
          refF4,
          refF5,
        ),
      ) as { t1: number; dt: number; n: number; totalPeaks: number };
      const counts = this.readOutI32();
      const peaks = this.readOutMatrixF64();
      const { t1, dt, n } = meta;
      const frames = new Array<{
        time: number;
        formants: { frequency: number; bandwidth: number }[];
      }>(n);
      let off = 0;
      for (let i = 0; i < n; i++) {
        const k = counts[i]!;
        const formants = new Array<{ frequency: number; bandwidth: number }>(k);
        for (let j = 0; j < k; j++) {
          formants[j] = {
            frequency: peaks[off]!,
            bandwidth: peaks[off + 1]!,
          };
          off += 2;
        }
        frames[i] = { time: t1 + i * dt, formants };
      }
      return { t1, dt, frames };
    }
    const json = this.exports.analyze_formants_json(
      sampleRate,
      timeStep,
      maxNumFormants,
      maxFormantFreq,
      windowLength,
      preEmphasisFrom,
      track,
      numTracks,
      refF1,
      refF2,
      refF3,
      refF4,
      refF5,
    );
    return JSON.parse(json) as FormantTier;
  }

  /** Praat `To Formant (burg)...` (and optional `Formant: Track...`). */
  analyzeFormants(
    samples: SampleArray,
    sampleRate: number,
    options: FormantOptions = {},
  ): FormantTier {
    this.writeSamples(samples);
    return this.analyzeActiveFormants(sampleRate, options);
  }

  /** Praat `To Harmonicity (ac/cc)...` on the active WASM sample buffer. */
  analyzeActiveHarmonicity(
    sampleRate: number,
    options: HarmonicityOptions = {},
  ): HarmonicityTier {
    const timeStep = options.timeStep ?? 0.01;
    const minPitch = options.minPitch ?? 75.0;
    const silenceThreshold = options.silenceThreshold ?? 0.1;
    const useCc = options.method === 'cc' ? 1 : 0;
    const periodsPerWindow = options.periodsPerWindow ?? (useCc ? 1.0 : 4.5);
    if (
      typeof this.exports.analyze_harmonicity_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_harmonicity_flat_json(
          sampleRate,
          timeStep,
          minPitch,
          silenceThreshold,
          periodsPerWindow,
          useCc,
        ),
      ) as { t1: number; dt: number; len: number };
      const raw = this.readOutMatrixF64();
      const values = new Array<number | null>(raw.length);
      for (let i = 0; i < raw.length; i++) {
        const v = raw[i]!;
        values[i] = Number.isNaN(v) ? null : v;
      }
      return { t1: meta.t1, dt: meta.dt, values };
    }
    const json = this.exports.analyze_harmonicity_json(
      sampleRate,
      timeStep,
      minPitch,
      silenceThreshold,
      periodsPerWindow,
      useCc,
    );
    return JSON.parse(json) as HarmonicityTier;
  }

  /** Praat `To Harmonicity (ac/cc)...` (HNR in dB). */
  analyzeHarmonicity(
    samples: SampleArray,
    sampleRate: number,
    options: HarmonicityOptions = {},
  ): HarmonicityTier {
    this.writeSamples(samples);
    return this.analyzeActiveHarmonicity(sampleRate, options);
  }

  /** Praat `To Spectrogram...` on the active WASM sample buffer. */
  analyzeActiveSpectrogram(
    sampleRate: number,
    options: SpectrogramOptions = {},
  ): Spectrogram {
    const windowLength = options.windowLength ?? 0.005;
    const maximumFrequency = options.maximumFrequency ?? 5000.0;
    const timeStep = options.timeStep ?? 0.002;
    const frequencyStep = options.frequencyStep ?? 20.0;
    const maxTimeColumns = options.maxTimeColumns ?? 0;
    if (
      typeof this.exports.analyze_spectrogram_meta_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const metaJson = this.exports.analyze_spectrogram_meta_json(
        sampleRate,
        windowLength,
        maximumFrequency,
        timeStep,
        frequencyStep,
        maxTimeColumns,
      );
      const meta = JSON.parse(metaJson) as Omit<Spectrogram, 'power'>;
      return { ...meta, power: this.readOutMatrixF64() };
    }
    const json = this.exports.analyze_spectrogram_json(
      sampleRate,
      windowLength,
      maximumFrequency,
      timeStep,
      frequencyStep,
      maxTimeColumns,
    );
    const parsed = JSON.parse(json) as Omit<Spectrogram, 'power'> & {
      power: number[];
    };
    return { ...parsed, power: Float64Array.from(parsed.power) };
  }

  /** Praat `To Spectrogram...`. */
  analyzeSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: SpectrogramOptions = {},
  ): Spectrogram {
    this.writeSamples(samples);
    return this.analyzeActiveSpectrogram(sampleRate, options);
  }

  /** Release any cached intermediate results held for the active WASM sample buffer. */
  clearCache(): void {
    this.exports.clear_analysis_cache?.();
  }

  /** Return cache hit/miss counters for intermediate reuse on the active WASM sample buffer. */
  getCacheStats(): { hits: number; misses: number } {
    return {
      hits: this.exports.analysis_cache_hits?.() ?? 0,
      misses: this.exports.analysis_cache_misses?.() ?? 0,
    };
  }

  /**
   * Precompute and cache both Mel and Bark filterbank spectrograms in a single
   * STFT pass when both share the same `windowLength` and `timeStep`.
   */
  prepareActiveMelAndBark(
    sampleRate: number,
    melOptions: FilterBankSpectrogramOptions = {},
    barkOptions: FilterBankSpectrogramOptions = {},
  ): void {
    if (typeof this.exports.prepare_mel_and_bark !== 'function') return;
    const melWin = melOptions.windowLength ?? 0.015;
    const barkWin = barkOptions.windowLength ?? 0.015;
    const melStep = melOptions.timeStep ?? 0.005;
    const barkStep = barkOptions.timeStep ?? 0.005;
    if (melWin !== barkWin || melStep !== barkStep) return;
    this.exports.prepare_mel_and_bark(
      sampleRate,
      melWin,
      melStep,
      melOptions.positionOfFirstFilter ?? 100.0,
      melOptions.distanceBetweenFilters ?? 100.0,
      melOptions.maximumFrequency ?? 0.0,
      barkOptions.positionOfFirstFilter ?? 1.0,
      barkOptions.distanceBetweenFilters ?? 1.0,
      barkOptions.maximumFrequency ?? 0.0,
    );
  }

  /** @internal Share the recording-wide FFT cutoff across worker slices. */
  prepareChunkRates(samples: SampleArray, sampleRate: number, rates: number[]) {
    if (!rates.length || typeof this.exports.resample_for_chunks !== 'function' ||
        typeof this.exports.begin_resampled_chunk !== 'function' || !this.hasMatrixReadout()) return [];
    this.writeSamples(samples);
    return rates.map(rate => {
      this.exports.resample_for_chunks(sampleRate, rate);
      return { rate, samples: this.readOutMatrixF64() };
    });
  }

  /** @internal Read core totals while keeping the padded pulses available to the tracker. */
  analyzeVoiceCore(sampleRate: number, opts: VoiceReportOptions, start: number, end: number) {
    const totals = JSON.parse(this.exports.analyze_voice_chunk_json(
      sampleRate, opts.pitchFloor ?? 75, opts.pitchCeiling ?? 600,
      opts.maxPeriodFactor ?? 1.3, opts.maxAmplitudeFactor ?? 1.6,
      opts.useFilteredAc ? 1 : 0, start, end,
    )) as VoiceTotals;
    return { totals, pulses: this.readOutMatrixF64() };
  }

  /** Praat glottal pulse, jitter, shimmer, voice breaks, and mean HNR voice report on the active WASM sample buffer. */
  analyzeActiveVoiceReport(
    sampleRate: number,
    options: VoiceReportOptions = {},
  ): VoiceReport {
    const pitchFloor = options.pitchFloor ?? 75.0;
    const pitchCeiling = options.pitchCeiling ?? 600.0;
    const maxPeriodFactor = options.maxPeriodFactor ?? 1.3;
    const maxAmplitudeFactor = options.maxAmplitudeFactor ?? 1.6;
    const useFilteredAc = options.useFilteredAc ? 1 : 0;
    if (
      typeof this.exports.analyze_voice_report_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_voice_report_flat_json(
          sampleRate,
          pitchFloor,
          pitchCeiling,
          maxPeriodFactor,
          maxAmplitudeFactor,
          useFilteredAc,
        ),
      ) as Omit<VoiceReport, 'pulses'> & { numPulses: number };
      const rawPulses = this.readOutMatrixF64();
      const pulses = new Array<number>(rawPulses.length);
      for (let i = 0; i < rawPulses.length; i++) {
        pulses[i] = rawPulses[i]!;
      }
      return {
        pulses,
        meanPitchHz: meta.meanPitchHz,
        meanHnrDb: meta.meanHnrDb,
        fractionLocallyUnvoiced: meta.fractionLocallyUnvoiced,
        numberOfVoiceBreaks: meta.numberOfVoiceBreaks,
        degreeOfVoiceBreaks: meta.degreeOfVoiceBreaks,
        jitter: meta.jitter,
        shimmer: meta.shimmer,
      };
    }
    if (typeof this.exports.analyze_voice_report_v2_json === 'function') {
      const json = this.exports.analyze_voice_report_v2_json(
        sampleRate,
        pitchFloor,
        pitchCeiling,
        maxPeriodFactor,
        maxAmplitudeFactor,
        useFilteredAc,
      );
      return JSON.parse(json) as VoiceReport;
    }
    const json = this.exports.analyze_voice_report_json(
      sampleRate,
      pitchFloor,
      pitchCeiling,
      maxPeriodFactor,
      maxAmplitudeFactor,
    );
    return JSON.parse(json) as VoiceReport;
  }

  /** Praat glottal pulse, jitter, shimmer, voice breaks, and mean HNR voice report. */
  analyzeVoiceReport(
    samples: SampleArray,
    sampleRate: number,
    options: VoiceReportOptions = {},
  ): VoiceReport {
    this.writeSamples(samples);
    return this.analyzeActiveVoiceReport(sampleRate, options);
  }

  /** Praat `To PowerCepstrogram...` + `Get CPPS...` on the active WASM sample buffer. */
  analyzeActiveCpps(
    sampleRate: number,
    options: CppsOptions = {},
    core?: { start: number; end: number; count?: number },
  ): CppsAnalysis {
    const pitchFloor = options.pitchFloor ?? 60.0;
    const timeStep = options.timeStep ?? 0.002;
    const maximumFrequency = options.maximumFrequency ?? 5000.0;
    const preEmphasisFrom = options.preEmphasisFrom ?? 50.0;
    const subtractTiltBeforeSmoothing =
      options.subtractTiltBeforeSmoothing === false ? 0 : 1;
    const timeAveragingWindow = options.timeAveragingWindow ?? 0.02;
    const quefrencyAveragingWindow = options.quefrencyAveragingWindow ?? 0.0005;
    const peakSearchPitchFloor = options.peakSearchPitchFloor ?? 60.0;
    const peakSearchPitchCeiling = options.peakSearchPitchCeiling ?? 330.0;
    const includeCepstrogram = options.includeCepstrogram ? 1 : 0;
    const maxTimeColumns = options.maxTimeColumns ?? 0;
    if (
      typeof this.exports.analyze_cepstrogram_cpps_meta_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const args = [
        sampleRate,
        pitchFloor,
        timeStep,
        maximumFrequency,
        preEmphasisFrom,
        subtractTiltBeforeSmoothing,
        timeAveragingWindow,
        quefrencyAveragingWindow,
        peakSearchPitchFloor,
        peakSearchPitchCeiling,
        includeCepstrogram,
        maxTimeColumns,
      ] as const;
      const v2 = this.exports.analyze_cepstrogram_cpps_v2_meta_json;
      const metaJson = typeof v2 === 'function'
        ? v2(...args, options.tiltLineQuefrencyMin ?? 0.001, options.tiltLineQuefrencyMax ?? 0.05,
          options.lineType === 'straight' ? 0 : 1,
          options.fitMethod === 'least_squares' ? 1 : options.fitMethod === 'robust' ? 2 : 0,
          options.interpolation === 'none' ? 1 : 0, core?.start ?? 0, core?.end ?? 0)
        : this.exports.analyze_cepstrogram_cpps_meta_json(...args);
      const parsed = JSON.parse(metaJson) as {
        cppCount?: number;
        cppsDb: number | null;
        cepstrogram: Omit<NonNullable<CppsAnalysis['cepstrogram']>, 'power'> | null;
      };
      if (core) core.count = parsed.cppCount;
      return {
        cppsDb: parsed.cppsDb,
        cepstrogram: parsed.cepstrogram
          ? { ...parsed.cepstrogram, power: this.readOutMatrixF64() }
          : null,
      };
    }
    const json = this.exports.analyze_cepstrogram_cpps_json(
      sampleRate,
      pitchFloor,
      timeStep,
      maximumFrequency,
      preEmphasisFrom,
      subtractTiltBeforeSmoothing,
      timeAveragingWindow,
      quefrencyAveragingWindow,
      peakSearchPitchFloor,
      peakSearchPitchCeiling,
      includeCepstrogram,
      maxTimeColumns,
    );
    const parsed = JSON.parse(json) as {
      cppsDb: number | null;
      cepstrogram:
        | (Omit<NonNullable<CppsAnalysis['cepstrogram']>, 'power'> & {
            power: number[];
          })
        | null;
    };
    return {
      cppsDb: parsed.cppsDb,
      cepstrogram: parsed.cepstrogram
        ? { ...parsed.cepstrogram, power: Float64Array.from(parsed.cepstrogram.power) }
        : null,
    };
  }

  /** Praat `To PowerCepstrogram...` + `Get CPPS...`. */
  analyzeCpps(
    samples: SampleArray,
    sampleRate: number,
    options: CppsOptions = {},
  ): CppsAnalysis {
    this.writeSamples(samples);
    return this.analyzeActiveCpps(sampleRate, options);
  }

  /** Praat `To MFCC...` on the active WASM sample buffer. */
  analyzeActiveMfcc(
    sampleRate: number,
    options: MfccOptions = {},
  ): MfccResult {
    const numCoeffs = options.numberOfCoefficients ?? 12;
    const windowLength = options.windowLength ?? 0.015;
    const timeStep = options.timeStep ?? 0.005;
    const positionOfFirstFilter = options.positionOfFirstFilter ?? 100.0;
    const distanceBetweenFilters = options.distanceBetweenFilters ?? 100.0;
    const maximumFrequency = options.maximumFrequency ?? 0.0;
    if (
      typeof this.exports.analyze_mfcc_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_mfcc_flat_json(
          sampleRate,
          numCoeffs,
          windowLength,
          timeStep,
          positionOfFirstFilter,
          distanceBetweenFilters,
          maximumFrequency,
        ),
      ) as {
        t1: number;
        dt: number;
        fminMel: number;
        fmaxMel: number;
        n: number;
        nc: number;
      };
      const raw = this.readOutMatrixF64();
      const { t1, dt, fminMel, fmaxMel, n, nc } = meta;
      const stride = 1 + nc;
      const frames = new Array<{ time: number; c0: number; coeffs: number[] }>(n);
      for (let i = 0; i < n; i++) {
        const base = i * stride;
        const coeffs = new Array<number>(nc);
        for (let j = 0; j < nc; j++) {
          coeffs[j] = raw[base + 1 + j]!;
        }
        frames[i] = {
          time: t1 + i * dt,
          c0: raw[base]!,
          coeffs,
        };
      }
      return { t1, dt, fminMel, fmaxMel, frames };
    }
    const json = this.exports.analyze_mfcc_json(
      sampleRate,
      numCoeffs,
      windowLength,
      timeStep,
      positionOfFirstFilter,
      distanceBetweenFilters,
      maximumFrequency,
    );
    return JSON.parse(json) as MfccResult;
  }

  /** Praat `To MFCC...`. */
  analyzeMfcc(
    samples: SampleArray,
    sampleRate: number,
    options: MfccOptions = {},
  ): MfccResult {
    this.writeSamples(samples);
    return this.analyzeActiveMfcc(sampleRate, options);
  }

  /** Praat `To MelSpectrogram...` on the active WASM sample buffer. */
  analyzeActiveMelSpectrogram(
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): FilterBankMatrix {
    const windowLength = options.windowLength ?? 0.015;
    const timeStep = options.timeStep ?? 0.005;
    const positionOfFirstFilter = options.positionOfFirstFilter ?? 100.0;
    const distanceBetweenFilters = options.distanceBetweenFilters ?? 100.0;
    const maximumFrequency = options.maximumFrequency ?? 0.0;
    const maxTimeColumns = options.maxTimeColumns ?? 0;
    if (
      typeof this.exports.analyze_filterbank_spectrogram_meta_json ===
        'function' &&
      this.hasMatrixReadout()
    ) {
      const metaJson = this.exports.analyze_filterbank_spectrogram_meta_json(
        sampleRate,
        0,
        windowLength,
        timeStep,
        positionOfFirstFilter,
        distanceBetweenFilters,
        maximumFrequency,
        maxTimeColumns,
      );
      const meta = JSON.parse(metaJson) as Omit<FilterBankMatrix, 'values'>;
      return { ...meta, values: this.readOutMatrixF64() };
    }
    const json = this.exports.analyze_filterbank_spectrogram_json(
      sampleRate,
      0,
      windowLength,
      timeStep,
      positionOfFirstFilter,
      distanceBetweenFilters,
      maximumFrequency,
      maxTimeColumns,
    );
    const parsed = JSON.parse(json) as Omit<FilterBankMatrix, 'values'> & {
      values: number[];
    };
    return { ...parsed, values: Float64Array.from(parsed.values) };
  }

  /** Praat `To MelSpectrogram...`. */
  analyzeMelSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): FilterBankMatrix {
    this.writeSamples(samples);
    return this.analyzeActiveMelSpectrogram(sampleRate, options);
  }

  /** Praat `To BarkSpectrogram...` on the active WASM sample buffer. */
  analyzeActiveBarkSpectrogram(
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): FilterBankMatrix {
    const windowLength = options.windowLength ?? 0.015;
    const timeStep = options.timeStep ?? 0.005;
    const positionOfFirstFilter = options.positionOfFirstFilter ?? 1.0;
    const distanceBetweenFilters = options.distanceBetweenFilters ?? 1.0;
    const maximumFrequency = options.maximumFrequency ?? 0.0;
    const maxTimeColumns = options.maxTimeColumns ?? 0;
    if (
      typeof this.exports.analyze_filterbank_spectrogram_meta_json ===
        'function' &&
      this.hasMatrixReadout()
    ) {
      const metaJson = this.exports.analyze_filterbank_spectrogram_meta_json(
        sampleRate,
        1,
        windowLength,
        timeStep,
        positionOfFirstFilter,
        distanceBetweenFilters,
        maximumFrequency,
        maxTimeColumns,
      );
      const meta = JSON.parse(metaJson) as Omit<FilterBankMatrix, 'values'>;
      return { ...meta, values: this.readOutMatrixF64() };
    }
    const json = this.exports.analyze_filterbank_spectrogram_json(
      sampleRate,
      1,
      windowLength,
      timeStep,
      positionOfFirstFilter,
      distanceBetweenFilters,
      maximumFrequency,
      maxTimeColumns,
    );
    const parsed = JSON.parse(json) as Omit<FilterBankMatrix, 'values'> & {
      values: number[];
    };
    return { ...parsed, values: Float64Array.from(parsed.values) };
  }

  /** Praat `To BarkSpectrogram...`. */
  analyzeBarkSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): FilterBankMatrix {
    this.writeSamples(samples);
    return this.analyzeActiveBarkSpectrogram(sampleRate, options);
  }

  /** Praat TD-PSOLA pitch & duration manipulation on the active WASM sample buffer. */
  manipulateActivePsola(
    sampleRate: number,
    options: PsolaOptions = {},
  ): Float64Array {
    const pitchCsv = (options.pitchPoints ?? [])
      .map((p) => `${p.time}:${p.frequency}`)
      .join(' ');
    const durCsv = (options.durationPoints ?? [])
      .map((d) => `${d.time}:${d.relativeDuration}`)
      .join(' ');
    const outLen = this.exports.manipulate_psola(
      sampleRate,
      pitchCsv,
      durCsv,
      options.pitchScale ?? 1.0,
      options.pitchShiftSemitones ?? 0.0,
      options.durationFactor ?? 1.0,
      options.pitchFloor ?? 75.0,
      options.pitchCeiling ?? 600.0,
    );
    return this.readOutSamplesF64(outLen);
  }

  /** Praat TD-PSOLA pitch & duration manipulation (`To Manipulation` + OLA resynthesis). */
  manipulatePsola(
    samples: SampleArray,
    sampleRate: number,
    options: PsolaOptions = {},
  ): Float64Array {
    this.writeSamples(samples);
    return this.manipulateActivePsola(sampleRate, options);
  }

  /** Praat `To Ltas...` and `Spectrum: Get centre of gravity...` on the active WASM sample buffer. */
  analyzeActiveSpectral(
    sampleRate: number,
    options: SpectralOptions = {},
  ): SpectralAnalysis {
    const bandwidth = options.bandwidth ?? 100.0;
    const power = options.power ?? 2.0;
    const fmin = options.fmin ?? 0.0;
    const fmax = options.fmax ?? 0.0;
    if (
      typeof this.exports.analyze_spectral_flat_json === 'function' &&
      this.hasMatrixReadout()
    ) {
      const meta = JSON.parse(
        this.exports.analyze_spectral_flat_json(
          sampleRate,
          bandwidth,
          power,
          fmin,
          fmax,
        ),
      ) as {
        f1: number;
        df: number;
        len: number;
        centerOfGravityHz: number | null;
        centerOfGravityWeight?: number;
      };
      const raw = this.readOutMatrixF64();
      const values = new Array<number>(raw.length);
      for (let i = 0; i < raw.length; i++) {
        values[i] = raw[i]!;
      }
      return {
        ltas: { f1: meta.f1, df: meta.df, values },
        centerOfGravityHz: meta.centerOfGravityHz,
        centerOfGravityWeight: meta.centerOfGravityWeight,
      };
    }
    const json = this.exports.analyze_spectral_json(
      sampleRate,
      bandwidth,
      power,
      fmin,
      fmax,
    );
    return JSON.parse(json) as SpectralAnalysis;
  }

  /** Praat `To Ltas...` and `Spectrum: Get centre of gravity...`. */
  analyzeSpectral(
    samples: SampleArray,
    sampleRate: number,
    options: SpectralOptions = {},
  ): SpectralAnalysis {
    this.writeSamples(samples);
    return this.analyzeActiveSpectral(sampleRate, options);
  }

  /** Complex, one-sided spectrum in Pa s. */
  analyzeSpectrum(samples: SampleArray, sampleRate: number): Spectrum {
    this.writeSamples(samples);
    const df = this.exports.analyze_spectrum(positive(sampleRate), 0);
    const data = this.readOutMatrixF64();
    return { df, real: data.subarray(0, data.length / 2), imaginary: data.subarray(data.length / 2) };
  }

  /** Signed real cepstrum of the log power spectrum. */
  analyzeCepstrum(samples: SampleArray, sampleRate: number): Cepstrum {
    this.writeSamples(samples);
    const dq = this.exports.analyze_spectrum(positive(sampleRate), 1);
    return { dq, values: this.readOutMatrixF64() };
  }

  analyzeLpc(samples: SampleArray, sampleRate: number, options: LpcOptions = {}): Lpc {
    const order = integer(options.order ?? 16, 1, 1024);
    const dt = positive(options.timeStep ?? 0.005);
    const window = positive(options.windowLength ?? 0.025);
    if (Math.round(2 * window * positive(sampleRate)) <= order) {
      throw new RangeError('LPC order must be smaller than the analysis frame.');
    }
    this.writeSamples(samples);
    this.exports.analyze_lpc(sampleRate, order, window, dt, nonnegative(options.preEmphasisFrom ?? 50));
    const data = this.readOutMatrixF64();
    const frames: Lpc['frames'] = [];
    for (let i = 0; i < data.length; i += order + 2) {
      const gain = data[i + 1]!;
      const coefficients = data.subarray(i + 2, i + 2 + (gain === 0 ? 0 : order));
      frames.push({ time: data[i]!, gain, coefficients });
    }
    return { t1: data[0] ?? 0, dt, sampleRate, frames };
  }

  analyzeFormantPath(samples: SampleArray, sampleRate: number, o: FormantPathOptions = {}): FormantPath {
    const dt = positive(o.timeStep ?? 0.005);
    this.writeSamples(samples);
    const number = integer(o.maxNumFormants ?? 5, 1, 64);
    if (o.coefficients && (!o.coefficients.length || o.coefficients.length > number)) {
      throw new RangeError('Provide one coefficient count per modeled formant.');
    }
    const meta = JSON.parse(this.exports.analyze_formant_path_json(
      positive(sampleRate), positive(o.middleCeiling ?? 5500), integer(o.steps ?? 4, 0, 64),
      positive(o.stepSize ?? 0.05), dt, positive(o.windowLength ?? 0.025),
      number, nonnegative(o.preEmphasisFrom ?? 50),
      o.findPath === false ? 0 : 1, integer(o.tracks ?? 4, 1, 64),
      nonnegative(o.qWeight ?? 1), nonnegative(o.frequencyWeight ?? 1),
      nonnegative(o.ceilingWeight ?? 1), nonnegative(o.stressWeight ?? 1),
      positive(o.stressWindow ?? 0.035), positive(o.stressPower ?? 1.25),
      nonnegative(o.intensityStepDb ?? 5), o.coefficients?.map(p => integer(p, 1, 64)).join(' ') ?? '',
      o.pathMode === 'minimum' ? 0 : 1,
    )) as [number, number, number[]] | null;
    if (!meta) throw new RangeError('Check FormantPath windows, coefficient counts, weights in [0,1] and maximum ceiling against Nyquist.');
    const [t1, n, ceilings] = meta;
    const counts = this.readOutI32();
    const data = this.readOutMatrixF64();
    const path = counts.slice(0, n);
    let k = 0;
    const stress = ceilings.map(() => new Array<number | null>(n));
    const intensityWeights = ceilings.map(() => new Array<number>(n));
    const candidates = ceilings.map((_, i) => ({
      t1, dt,
      frames: Array.from({ length: n }, (_, j) => {
        const value = data[k++]!;
        stress[i]![j] = Number.isNaN(value) ? null : value;
        intensityWeights[i]![j] = data[k++]!;
        const formants = Array.from({ length: counts[(i + 1) * n + j]! }, () =>
          ({ frequency: data[k++]!, bandwidth: data[k++]! }));
        return { time: t1 + j * dt, formants };
      }),
    }));
    const frames = Array.from(path, (c, j) => candidates[c]!.frames[j]!);
    return { ceilings, path, candidates, stress, intensityWeights, selected: { t1, dt, frames } };
  }

  /** Energy-based VAD and a Praat long-format TextGrid. */
  detectSilences(samples: SampleArray, sampleRate: number, o: SilenceOptions = {}): SilenceResult {
    const threshold = o.thresholdDb ?? -25;
    if (!Number.isFinite(threshold) || threshold >= 0) throw new RangeError('thresholdDb must be negative.');
    const silent = o.silentLabel ?? 'silent';
    const sounding = o.soundingLabel ?? 'sounding';
    if (silent === sounding) throw new RangeError('Use distinct silence and sound labels.');
    this.writeSamples(samples);
    const [textGrid, runs] = JSON.parse(this.exports.detect_silences_json(
      positive(sampleRate), positive(o.pitchFloor ?? 100), nonnegative(o.timeStep ?? 0), threshold,
      nonnegative(o.minSilence ?? 0.1), nonnegative(o.minSounding ?? 0.1), silent, sounding,
    )) as [string, [number, number, string][]];
    return { textGrid, intervals: runs.map(([xmin, xmax, text]) => ({ xmin, xmax, text })) };
  }

  /** Praat speech activity using long-term spectral flatness and a silence gate. */
  detectSpeechActivity(samples: SampleArray, sampleRate: number, o: SpeechActivityOptions = {}): SpeechActivityResult {
    const low = positive(o.minFrequency ?? 70);
    const high = Math.min(positive(o.maxFrequency ?? 6000), positive(sampleRate) / 2);
    const flatness = o.flatnessThreshold ?? -10;
    const threshold = o.thresholdDb ?? -35;
    const silent = o.silentLabel ?? 'non-speech';
    const sounding = o.soundingLabel ?? 'speech';
    const mode = o.mode ?? 'praat';
    if (mode !== 'praat' && mode !== 'adaptive') {
      throw new RangeError('Speech activity mode must be "praat" or "adaptive".');
    }
    if (low >= high || !Number.isFinite(flatness) || !Number.isFinite(threshold) || threshold >= 0 || silent === sounding) {
      throw new RangeError('Check speech frequency range, thresholds and distinct labels.');
    }
    this.writeSamples(samples);
    const [textGrid, raw] = JSON.parse(this.exports.detect_speech_activity_json(sampleRate,
      nonnegative(o.timeStep ?? 0), positive(o.longWindow ?? 0.3), positive(o.shortWindow ?? 0.1),
      low, high, flatness, threshold, nonnegative(o.minSilence ?? 0.1),
      nonnegative(o.minSounding ?? 0.1), silent, sounding, mode === 'adaptive' ? 1 : 0,
    )) as [string, [string, [number, number, string][]][]];
    const tiers = raw.map(([name, runs]) => ({
      name, intervals: runs.map(([xmin, xmax, text]) => ({ xmin, xmax, text })),
    }));
    return { textGrid, tiers, intervals: tiers[0]!.intervals };
  }

  changeGender(samples: SampleArray, sampleRate: number, o: ChangeGenderOptions = {}): Float64Array {
    const ratio = positive(o.formantShiftRatio ?? 1.2);
    const duration = positive(o.durationFactor ?? 1);
    const seed = o.seed ?? 5489;
    if (!Number.isSafeInteger(seed) || seed < 0) {
      throw new RangeError('seed must be a non-negative safe integer.');
    }
    if (duration * ratio < 0.1 || duration * ratio > 10) {
      throw new RangeError('durationFactor times formantShiftRatio must be in [0.1, 10].');
    }
    if (samples.length * duration * Math.max(1, ratio) > 0x3fffffff) {
      throw new RangeError('Requested synthesis exceeds the sample limit.');
    }
    this.writeSamples(samples);
    const n = this.exports.change_gender(positive(sampleRate), positive(o.pitchFloor ?? 75),
      positive(o.pitchCeiling ?? 600), ratio, nonnegative(o.pitchMedian ?? 0),
      nonnegative(o.pitchRangeFactor ?? 1), duration, seed);
    if (n < 0) throw new RangeError('Check pitch bounds and keep target frequencies positive and below Nyquist.');
    return this.readOutSamplesF64(n);
  }

  analyzeTone(samples: SampleArray, sampleRate: number, options: ToneOptions = {}): ToneContour {
    this.writeSamples(samples);
    return this.analyzeActiveTone(sampleRate, options);
  }

  /** Reuse the cached AC pitch when extracting multiple intervals. */
  analyzeActiveTone(sampleRate: number, o: ToneOptions = {}): ToneContour {
    const low = o.lowHz === undefined ? 0 : positive(o.lowHz);
    const high = o.highHz === undefined ? 0 : positive(o.highHz);
    const start = o.start === undefined ? -1 : nonnegative(o.start);
    const end = o.end === undefined ? -1 : nonnegative(o.end);
    const floor = positive(o.pitchFloor ?? 75);
    const ceiling = positive(o.pitchCeiling ?? 600);
    if ((low === 0) !== (high === 0) || low > high || (end >= 0 && end < start) || floor >= ceiling) {
      throw new RangeError('Provide an ordered pitch range, both speaker bounds and an ordered interval.');
    }
    const [lowHz, highHz, reference] = JSON.parse(this.exports.analyze_tone_meta_json(positive(sampleRate), floor, ceiling,
      nonnegative(o.timeStep ?? 0), low, high, start, end, integer(o.count ?? 0, 0, 1000000)));
    const raw = this.readOutMatrixF64();
    const get = (i: number) => Number.isNaN(raw[i]!) ? null : raw[i]!;
    const points: ToneContour['points'] = [];
    for (let i = 0; i < raw.length; i += 6) {
      points.push({ time: raw[i]!, frequency: get(i + 1), semitones: get(i + 2),
        z: get(i + 3), normalized: get(i + 4), level: get(i + 5) });
    }
    return { low: lowHz, high: highHz, reference, points };
  }

  /** Closed-end Euclidean DTW of two flat row-major sequences. */
  dtw(a: SampleArray, b: SampleArray, o: DtwOptions = {}): DtwResult {
    const dims = integer(o.dimensions ?? 1, 1);
    const radius = o.radius === undefined ? -1 : integer(o.radius, 0);
    const limit = integer(o.maxCells ?? 16000000, 1);
    if (!a.length || !b.length || a.length % dims || b.length % dims) {
      throw new RangeError('DTW requires complete, non-empty feature rows.');
    }
    if (Math.max(a.length, b.length) / dims > limit) throw new RangeError('DTW exceeds maxCells.');
    this.exports.alloc_dtw(a.length, b.length);
    for (const [side, row] of [a, b].entries()) {
      if (!this.ensureStaging()) {
        for (let i = 0; i < row.length; i++) this.exports.set_dtw_value(side, i, row[i]!);
        continue;
      }
      const buf = this.stagingF64!;
      for (let i = 0; i < row.length; i += buf.length) {
        const n = Math.min(buf.length, row.length - i);
        if (row instanceof Float64Array || row instanceof Float32Array) {
          buf.set(row.subarray(i, i + n));
        } else {
          for (let j = 0; j < n; j++) buf[j] = row[i + j]!;
        }
        this.exports.copy_dtw_f64_from_staging(side, i, n);
      }
    }
    const cost = this.exports.align_dtw(dims, radius, limit);
    if (!Number.isFinite(cost)) throw new RangeError('Check DTW features, radius and maxCells.');
    const pairs = this.readOutI32();
    const path: DtwResult['path'] = [];
    for (let i = 0; i < pairs.length; i += 2) path.push([pairs[i]!, pairs[i + 1]!]);
    return { cost, distance: cost / path.length, path };
  }

  analyzeTextGridBatch(inputs: readonly TextGridInput[], options: TextGridAnalysisOptions = {}): TextGridBatchResult[] {
    return inputs.map(({ id, samples, sampleRate, textGrid, options: local }) => {
      try {
        const segments = this.analyzeTextGridSegments(samples, positive(sampleRate), textGrid, { ...options, ...local });
        return { id, segments };
      } catch (e) {
        return { id, error: e instanceof Error ? e.message : String(e) };
      }
    });
  }

  /** Parse a Praat `.TextGrid` string and summarize acoustic segments on the active WASM sample buffer. */
  analyzeActiveTextGridSegments(
    sampleRate: number,
    textGridSource: string,
    options: TextGridAnalysisOptions = {},
  ): SegmentSummary[] {
    const trajectory = options.trajectoryPoints ?? [0.2, 0.5, 0.8];
    if (trajectory.some(x => !Number.isFinite(x) || x < 0 || x > 1)) {
      throw new RangeError('Trajectory positions must be in [0, 1].');
    }
    const args = [
      sampleRate,
      textGridSource,
      options.tierName ?? '',
      options.minPitch ?? 100.0,
      options.pitchFloor ?? 75.0,
      options.pitchCeiling ?? 600.0,
      options.maxNumFormants ?? 5,
      options.maxFormantFreq ?? 5500.0,
      options.useFormantTracking ? 1 : 0,
    ] as const;
    const custom = options.trajectoryPoints || options.skipEmpty === false || options.energyIntensity === false;
    const json = custom
      ? this.exports.analyze_textgrid_v2_json(...args, trajectory.join(' '),
          options.skipEmpty === false ? 0 : 1, options.energyIntensity === false ? 0 : 1)
      : this.exports.analyze_textgrid_json(...args);
    const parsed = JSON.parse(json) as {
      segments?: SegmentSummary[];
      error?: string;
    };
    if (parsed.error) {
      throw new Error(parsed.error);
    }
    return parsed.segments ?? [];
  }

  /** Parse a Praat `.TextGrid` string and summarize acoustic segments. */
  analyzeTextGridSegments(
    samples: SampleArray,
    sampleRate: number,
    textGridSource: string,
    options: TextGridAnalysisOptions = {},
  ): SegmentSummary[] {
    this.writeSamples(samples);
    return this.analyzeActiveTextGridSegments(
      sampleRate,
      textGridSource,
      options,
    );
  }

  /**
   * Run any selected subset of acoustic analyses on the active WASM sample
   * buffer in one pass, automatically sharing and reusing intermediate results
   * (pitch/HNR/pulses for voice report, resampled+pre-emphasized signal across
   * formants & CPPS, STFT/MelSpectrogram across Mel/Bark/MFCC, and full-signal
   * real FFT power spectrum across LTAS & CoG).
   */
  analyzeActive(
    sampleCount: number,
    sampleRate: number,
    options: MultiAnalysisOptions = {},
  ): MultiAnalysisResult {
    const out: MultiAnalysisResult = {
      sampleRate,
      duration: sampleRate > 0 ? sampleCount / sampleRate : 0,
    };
    const pick = <T,>(v: boolean | T | undefined): T | null => {
      if (!v) return null;
      return v === true ? ({} as T) : v;
    };

    const intOpts = pick<IntensityOptions>(options.intensity);
    if (intOpts) {
      out.intensity = this.analyzeActiveIntensity(sampleRate, intOpts);
    }

    // Voice / Pitch group: pitch -> harmonicity -> voiceReport share PitchTier,
    // HarmonicityTier, PointProcess, and global stats.
    const pitchOpts = pick<PitchOptions>(options.pitch);
    if (pitchOpts) {
      out.pitch = this.analyzeActivePitch(sampleRate, pitchOpts);
    }
    const hnrOpts = pick<HarmonicityOptions>(options.harmonicity);
    if (hnrOpts) {
      out.harmonicity = this.analyzeActiveHarmonicity(sampleRate, hnrOpts);
    }
    const vrOpts = pick<VoiceReportOptions>(options.voiceReport);
    if (vrOpts) {
      out.voiceReport = this.analyzeActiveVoiceReport(sampleRate, vrOpts);
    }

    // Resampled + pre-emphasized group: formants <-> cpps share resampling + pre-emphasis.
    const formantOpts = pick<FormantOptions>(options.formants);
    if (formantOpts) {
      out.formants = this.analyzeActiveFormants(sampleRate, formantOpts);
    }
    const cppsOpts = pick<CppsOptions>(options.cpps);
    if (cppsOpts) {
      out.cpps = this.analyzeActiveCpps(sampleRate, cppsOpts);
    }

    // Filterbank group: mel + bark share one STFT pass; mfcc reuses MelSpectrogram.
    const melOpts = pick<FilterBankSpectrogramOptions>(options.melSpectrogram);
    const barkOpts = pick<FilterBankSpectrogramOptions>(options.barkSpectrogram);
    const mfccOpts = pick<MfccOptions>(options.mfcc);
    if (barkOpts && (melOpts || mfccOpts)) {
      const effectiveMel: FilterBankSpectrogramOptions = melOpts ?? {
        windowLength: mfccOpts!.windowLength,
        timeStep: mfccOpts!.timeStep,
        positionOfFirstFilter: mfccOpts!.positionOfFirstFilter,
        distanceBetweenFilters: mfccOpts!.distanceBetweenFilters,
        maximumFrequency: mfccOpts!.maximumFrequency,
      };
      this.prepareActiveMelAndBark(sampleRate, effectiveMel, barkOpts);
    }
    if (melOpts) {
      out.melSpectrogram = this.analyzeActiveMelSpectrogram(sampleRate, melOpts);
    }
    if (barkOpts) {
      out.barkSpectrogram = this.analyzeActiveBarkSpectrogram(
        sampleRate,
        barkOpts,
      );
    }
    if (mfccOpts) {
      out.mfcc = this.analyzeActiveMfcc(sampleRate, mfccOpts);
    }

    const sgOpts = pick<SpectrogramOptions>(options.spectrogram);
    if (sgOpts) {
      out.spectrogram = this.analyzeActiveSpectrogram(sampleRate, sgOpts);
    }

    const spectralOpts = pick<SpectralOptions>(options.spectral);
    if (spectralOpts) {
      out.spectral = this.analyzeActiveSpectral(sampleRate, spectralOpts);
    }

    return out;
  }

  /**
   * Run any selected subset of acoustic analyses on `samples` in one pass with
   * automatic intermediate result reuse.
   */
  analyze(
    samples: SampleArray,
    sampleRate: number,
    options: MultiAnalysisOptions = {},
  ): MultiAnalysisResult {
    const n = this.writeSamples(samples);
    return this.analyzeActive(n, sampleRate, options);
  }

  /** Run intensity, pitch, formants (plus any optional extras) on the active WASM sample buffer. */
  analyzeActiveBufferAll(
    sampleCount: number,
    sampleRate: number,
    options: AnalyzeAllOptions = {},
  ): AcousticAnalysis {
    const res = this.analyzeActive(sampleCount, sampleRate, {
      ...options,
      intensity: options.intensity ?? true,
      pitch: options.pitch ?? true,
      formants: options.formants ?? true,
    });
    return res as AcousticAnalysis;
  }

  /** Run intensity, pitch, formants (plus any optional extras) in one pass with intermediate reuse. */
  analyzeAll(
    samples: SampleArray,
    sampleRate: number,
    options: AnalyzeAllOptions = {},
  ): AcousticAnalysis {
    const n = this.writeSamples(samples);
    return this.analyzeActiveBufferAll(n, sampleRate, options);
  }

  /** Legacy CSV boundary preserved for compatibility with older callers. */
  analyzeCsv(samplesCsv: string, sampleRate: number): unknown {
    return JSON.parse(this.exports.analyze_csv(samplesCsv, sampleRate));
  }

  /** Create a real-time sliding-window streaming session backed by the WASM ring buffer. */
  createStreamSession(options: StreamSessionOptions = {}): NganStreamSession {
    return new NganStreamSession(this, options);
  }

  /** Start live microphone analysis via `AudioWorklet` + WASM ring buffer. */
  startMicrophoneStream(
    options: MicrophoneStreamOptions = {},
  ): Promise<MicrophoneStreamHandle> {
    return startMicrophoneStream(this, options);
  }

  /** Analyze long audio recordings using overlap-save chunking and progress callbacks. */
  analyzeLongAudio(
    samples: SampleArray,
    sampleRate: number,
    options: LongAudioAnalysisOptions = {},
  ): Promise<LongAudioAnalysisResult> {
    return runLongAudio(this, samples, sampleRate, options);
  }

  /** Stream overlap-save chunked analyses for long audio as an `AsyncGenerator`. */
  streamLongAudio(
    samples: SampleArray,
    sampleRate: number,
    options: LongAudioAnalysisOptions = {},
  ): AsyncGenerator<AudioChunkAnalysisResult, void, unknown> {
    return runStreamLongAudio(this, samples, sampleRate, options);
  }
}

/**
 * Load the `ngan` WebAssembly GC module and return a ready-to-use `NganEngine`.
 */
export async function createNgan(
  options: NganInitOptions = {},
): Promise<NganEngine> {
  const exports = await loadNganWasm(options);
  return new NganEngine(exports);
}
