// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import type { NganEngine } from './index.js';
import type {
  AudioChunkAnalysisResult,
  AudioChunkDescriptor,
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
  LongAudioProgress,
  MfccOptions,
  MfccResult,
  PitchOptions,
  PitchTier,
  PowerCepstrogram,
  SampleArray,
  SpectralAnalysis,
  SpectralOptions,
  Spectrogram,
  SpectrogramOptions,
  VoiceReport,
  VoiceReportOptions,
} from './types.js';

function createAbortError(): Error {
  const err = new Error('Long-audio analysis aborted');
  err.name = 'AbortError';
  return err;
}

function yieldToEventLoop(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

function sliceSamples(
  samples: SampleArray,
  start: number,
  end: number,
): SampleArray {
  if (samples instanceof Float32Array || samples instanceof Float64Array) {
    return samples.subarray(start, end);
  }
  return samples.slice(start, end);
}

/**
 * Plan overlap-save sample/time chunks for arbitrarily long audio so
 * frame windows and Viterbi pitch/formant trackers stay accurate across
 * chunk boundaries.
 */
export function planAudioChunks(
  totalSamples: number,
  sampleRate: number,
  options: {
    chunkDurationSeconds?: number;
    overlapDurationSeconds?: number;
  } = {},
): AudioChunkDescriptor[] {
  if (totalSamples <= 0 || sampleRate <= 0) {
    return [];
  }
  const chunkDurationSeconds = Math.max(0.1, options.chunkDurationSeconds ?? 30);
  const overlapDurationSeconds = Math.max(
    0,
    options.overlapDurationSeconds ?? 0.5,
  );
  const chunkSamples = Math.max(1, Math.round(chunkDurationSeconds * sampleRate));
  const overlapSamples = Math.max(
    0,
    Math.round(overlapDurationSeconds * sampleRate),
  );
  const totalChunks = Math.max(1, Math.ceil(totalSamples / chunkSamples));
  const chunks: AudioChunkDescriptor[] = [];

  for (let chunkIndex = 0; chunkIndex < totalChunks; chunkIndex++) {
    const coreStartSample = chunkIndex * chunkSamples;
    const coreEndSample = Math.min(totalSamples, coreStartSample + chunkSamples);
    const sliceStartSample = Math.max(0, coreStartSample - overlapSamples);
    const sliceEndSample = Math.min(totalSamples, coreEndSample + overlapSamples);
    chunks.push({
      chunkIndex,
      totalChunks,
      coreStartSample,
      coreEndSample,
      sliceStartSample,
      sliceEndSample,
      coreStartTime: coreStartSample / sampleRate,
      coreEndTime: coreEndSample / sampleRate,
      sliceStartTime: sliceStartSample / sampleRate,
      sliceEndTime: sliceEndSample / sampleRate,
    });
  }
  return chunks;
}

function inCoreWindow(
  t: number,
  coreStartTime: number,
  coreEndTime: number,
  isLast: boolean,
): boolean {
  const eps = 1e-9;
  if (t < coreStartTime - eps) return false;
  return isLast ? t <= coreEndTime + eps : t < coreEndTime - eps;
}

function trimIntensity(
  tier: IntensityTier,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): IntensityTier {
  const values: number[] = [];
  let firstTime: number | null = null;
  for (let i = 0; i < tier.values.length; i++) {
    const t = offset + tier.t1 + i * tier.dt;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      if (firstTime === null) firstTime = t;
      values.push(tier.values[i]!);
    }
  }
  return {
    t1: firstTime ?? coreStart,
    dt: tier.dt,
    values,
  };
}

function trimPitch(
  tier: PitchTier,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): PitchTier {
  const frames = [];
  for (const fr of tier.frames) {
    const t = offset + fr.time;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      frames.push({ ...fr, time: t });
    }
  }
  return {
    t1: frames[0]?.time ?? coreStart,
    dt: tier.dt,
    frames,
  };
}

function trimFormants(
  tier: FormantTier,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): FormantTier {
  const frames = [];
  for (const fr of tier.frames) {
    const t = offset + fr.time;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      frames.push({ ...fr, time: t });
    }
  }
  return {
    t1: frames[0]?.time ?? coreStart,
    dt: tier.dt,
    frames,
  };
}

function trimHarmonicity(
  tier: HarmonicityTier,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): HarmonicityTier {
  const values: (number | null)[] = [];
  let firstTime: number | null = null;
  for (let i = 0; i < tier.values.length; i++) {
    const t = offset + tier.t1 + i * tier.dt;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      if (firstTime === null) firstTime = t;
      values.push(tier.values[i] ?? null);
    }
  }
  return {
    t1: firstTime ?? coreStart,
    dt: tier.dt,
    values,
  };
}

function findCoreColumnRange(
  nt: number,
  t1: number,
  dt: number,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): { start: number; end: number; firstTime: number | null } {
  let start = -1;
  let end = 0;
  let firstTime: number | null = null;
  for (let col = 0; col < nt; col++) {
    const t = offset + t1 + col * dt;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      if (start < 0) {
        start = col;
        firstTime = t;
      }
      end = col + 1;
    } else if (start >= 0) {
      break;
    }
  }
  return start < 0 ? { start: 0, end: 0, firstTime: null } : { start, end, firstTime };
}

function trimSpectrogram(
  sg: Spectrogram,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): Spectrogram {
  const nt = sg.numberOfTimeFrames;
  const nf = sg.numberOfFrequencyBands;
  const { start, end, firstTime } = findCoreColumnRange(
    nt,
    sg.t1,
    sg.dt,
    offset,
    coreStart,
    coreEnd,
    isLast,
  );
  const ntOut = end - start;
  const power = new Float64Array(nf * ntOut);
  let maxPower = 0;
  if (ntOut > 0) {
    const src = sg.power;
    for (let b = 0; b < nf; b++) {
      const srcRow = b * nt + start;
      const dstRow = b * ntOut;
      power.set(src.subarray(srcRow, srcRow + ntOut), dstRow);
      for (let j = 0; j < ntOut; j++) {
        const p = power[dstRow + j]!;
        if (p > maxPower) maxPower = p;
      }
    }
  }
  return {
    t1: firstTime ?? coreStart,
    dt: sg.dt,
    numberOfTimeFrames: ntOut,
    f1: sg.f1,
    df: sg.df,
    numberOfFrequencyBands: nf,
    maxPower,
    power,
  };
}

function trimFilterBank(
  fb: FilterBankMatrix,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): FilterBankMatrix {
  const nt = fb.numberOfTimeFrames;
  const nf = fb.numberOfFilters;
  const { start, end, firstTime } = findCoreColumnRange(
    nt,
    fb.t1,
    fb.dt,
    offset,
    coreStart,
    coreEnd,
    isLast,
  );
  const ntOut = end - start;
  const values = new Float64Array(nf * ntOut);
  if (ntOut > 0) {
    const src = fb.values;
    for (let b = 0; b < nf; b++) {
      const srcRow = b * nt + start;
      values.set(src.subarray(srcRow, srcRow + ntOut), b * ntOut);
    }
  }
  return {
    scale: fb.scale,
    t1: firstTime ?? coreStart,
    dt: fb.dt,
    numberOfTimeFrames: ntOut,
    f1: fb.f1,
    df: fb.df,
    numberOfFilters: nf,
    values,
  };
}

function trimMfcc(
  m: MfccResult,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): MfccResult {
  const frames = [];
  for (const fr of m.frames) {
    const t = offset + fr.time;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      frames.push({ ...fr, time: t });
    }
  }
  return {
    t1: frames[0]?.time ?? coreStart,
    dt: m.dt,
    fminMel: m.fminMel,
    fmaxMel: m.fmaxMel,
    frames,
  };
}

function trimCepstrogram(
  pc: PowerCepstrogram,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): PowerCepstrogram {
  const nt = pc.numberOfTimeFrames;
  const nq = pc.numberOfQuefrencyBins;
  const { start, end, firstTime } = findCoreColumnRange(
    nt,
    pc.t1,
    pc.dt,
    offset,
    coreStart,
    coreEnd,
    isLast,
  );
  const ntOut = end - start;
  const power = new Float64Array(nq * ntOut);
  let maxPower = 0;
  if (ntOut > 0) {
    const src = pc.power;
    for (let q = 0; q < nq; q++) {
      const srcRow = q * nt + start;
      const dstRow = q * ntOut;
      power.set(src.subarray(srcRow, srcRow + ntOut), dstRow);
      for (let j = 0; j < ntOut; j++) {
        const p = power[dstRow + j]!;
        if (p > maxPower) maxPower = p;
      }
    }
  }
  return {
    t1: firstTime ?? coreStart,
    dt: pc.dt,
    numberOfTimeFrames: ntOut,
    q1: pc.q1,
    dq: pc.dq,
    numberOfQuefrencyBins: nq,
    maxPower,
    power,
  };
}

function trimVoiceReport(
  vr: VoiceReport,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
): VoiceReport {
  const pulses: number[] = [];
  for (const p of vr.pulses) {
    const t = offset + p;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      pulses.push(t);
    }
  }
  return { ...vr, pulses };
}

function resolveOpt<T>(
  opt: boolean | T | undefined,
  defaultEnabled: boolean,
): T | null {
  if (opt === undefined) {
    return defaultEnabled ? ({} as T) : null;
  }
  if (opt === false) return null;
  if (opt === true) return {} as T;
  return opt;
}

/**
 * Analyze a pre-sliced overlap-save chunk (`samples[sliceStartSample..sliceEndSample]`)
 * on `engine`, shifting timestamps to absolute recording time, trimming overlap
 * margins, and automatically reusing cached WASM intermediates across all
 * enabled analyses in the chunk.
 */
export function analyzeAudioChunkSlice(
  engine: NganEngine,
  slice: SampleArray,
  sampleRate: number,
  descriptor: AudioChunkDescriptor,
  options: LongAudioAnalysisOptions = {},
): AudioChunkAnalysisResult {
  engine.writeSamples(slice);

  const offset = descriptor.sliceStartTime;
  const isLast = descriptor.chunkIndex === descriptor.totalChunks - 1;
  const out: AudioChunkAnalysisResult = {
    chunkIndex: descriptor.chunkIndex,
    totalChunks: descriptor.totalChunks,
    startTime: descriptor.coreStartTime,
    endTime: descriptor.coreEndTime,
    duration: descriptor.coreEndTime - descriptor.coreStartTime,
  };

  const intOpts = resolveOpt<IntensityOptions>(options.intensity, true);
  if (intOpts) {
    out.intensity = trimIntensity(
      engine.analyzeActiveIntensity(sampleRate, intOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  // Voice/Pitch group: pitch -> harmonicity -> voiceReport share cached intermediates.
  const pitchOpts = resolveOpt<PitchOptions>(options.pitch, true);
  if (pitchOpts) {
    out.pitch = trimPitch(
      engine.analyzeActivePitch(sampleRate, pitchOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  const hnrOpts = resolveOpt<HarmonicityOptions>(options.harmonicity, false);
  if (hnrOpts) {
    out.harmonicity = trimHarmonicity(
      engine.analyzeActiveHarmonicity(sampleRate, hnrOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  const vrOpts = resolveOpt<VoiceReportOptions>(options.voiceReport, false);
  if (vrOpts) {
    out.voiceReport = trimVoiceReport(
      engine.analyzeActiveVoiceReport(sampleRate, vrOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  // Formants + CPPS share resampled & pre-emphasized signal when cutoffs match.
  const formantOpts = resolveOpt<FormantOptions>(options.formants, true);
  if (formantOpts) {
    out.formants = trimFormants(
      engine.analyzeActiveFormants(sampleRate, formantOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  const cppsOpts = resolveOpt<CppsOptions>(options.cpps, false);
  if (cppsOpts) {
    const rawCpps = engine.analyzeActiveCpps(sampleRate, cppsOpts);
    out.cpps = {
      cppsDb: rawCpps.cppsDb,
      cepstrogram: rawCpps.cepstrogram
        ? trimCepstrogram(
            rawCpps.cepstrogram,
            offset,
            descriptor.coreStartTime,
            descriptor.coreEndTime,
            isLast,
          )
        : null,
    };
  }

  const sgOpts = resolveOpt<SpectrogramOptions>(options.spectrogram, false);
  if (sgOpts) {
    out.spectrogram = trimSpectrogram(
      engine.analyzeActiveSpectrogram(sampleRate, sgOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  // Filterbank group: mel + bark share one STFT pass; mfcc reuses MelSpectrogram.
  const melOpts = resolveOpt<FilterBankSpectrogramOptions>(
    options.melSpectrogram,
    false,
  );
  const barkOpts = resolveOpt<FilterBankSpectrogramOptions>(
    options.barkSpectrogram,
    false,
  );
  const mfccOpts = resolveOpt<MfccOptions>(options.mfcc, false);
  if (barkOpts && (melOpts || mfccOpts)) {
    const effectiveMel: FilterBankSpectrogramOptions = melOpts ?? {
      windowLength: mfccOpts!.windowLength,
      timeStep: mfccOpts!.timeStep,
      positionOfFirstFilter: mfccOpts!.positionOfFirstFilter,
      distanceBetweenFilters: mfccOpts!.distanceBetweenFilters,
      maximumFrequency: mfccOpts!.maximumFrequency,
    };
    engine.prepareActiveMelAndBark(sampleRate, effectiveMel, barkOpts);
  }
  if (melOpts) {
    out.melSpectrogram = trimFilterBank(
      engine.analyzeActiveMelSpectrogram(sampleRate, melOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }
  if (barkOpts) {
    out.barkSpectrogram = trimFilterBank(
      engine.analyzeActiveBarkSpectrogram(sampleRate, barkOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }
  if (mfccOpts) {
    out.mfcc = trimMfcc(
      engine.analyzeActiveMfcc(sampleRate, mfccOpts),
      offset,
      descriptor.coreStartTime,
      descriptor.coreEndTime,
      isLast,
    );
  }

  const spectralOpts = resolveOpt<SpectralOptions>(options.spectral, false);
  if (spectralOpts) {
    out.spectral = engine.analyzeActiveSpectral(sampleRate, spectralOpts);
  }

  return out;
}

/**
 * Analyze one overlap-save chunk on `engine`, shifting timestamps to absolute
 * recording time and trimming the overlap margins cleanly.
 */
export function analyzeAudioChunk(
  engine: NganEngine,
  samples: SampleArray,
  sampleRate: number,
  descriptor: AudioChunkDescriptor,
  options: LongAudioAnalysisOptions = {},
): AudioChunkAnalysisResult {
  const slice = sliceSamples(
    samples,
    descriptor.sliceStartSample,
    descriptor.sliceEndSample,
  );
  return analyzeAudioChunkSlice(engine, slice, sampleRate, descriptor, options);
}

/**
 * Merge an ordered array of per-chunk analyses into continuous recording-level
 * tiers.
 */
export function mergeChunkAnalyses(
  chunks: AudioChunkAnalysisResult[],
  sampleRate: number,
  totalDuration: number,
): LongAudioAnalysisResult {
  const result: LongAudioAnalysisResult = {
    sampleRate,
    duration: totalDuration,
    totalChunks: chunks.length,
    chunks,
  };
  if (chunks.length === 0) return result;

  if (chunks.some((c) => c.intensity !== undefined)) {
    const first = chunks.find((c) => c.intensity && c.intensity.values.length > 0)
      ?.intensity;
    const values: number[] = [];
    for (const c of chunks) {
      if (c.intensity) values.push(...c.intensity.values);
    }
    result.intensity = {
      t1: first?.t1 ?? 0,
      dt: first?.dt ?? 0,
      values,
    };
  }

  if (chunks.some((c) => c.pitch !== undefined)) {
    const first = chunks.find((c) => c.pitch && c.pitch.frames.length > 0)?.pitch;
    const frames = [];
    for (const c of chunks) {
      if (c.pitch) frames.push(...c.pitch.frames);
    }
    result.pitch = {
      t1: frames[0]?.time ?? first?.t1 ?? 0,
      dt: first?.dt ?? 0,
      frames,
    };
  }

  if (chunks.some((c) => c.formants !== undefined)) {
    const first = chunks.find((c) => c.formants && c.formants.frames.length > 0)
      ?.formants;
    const frames = [];
    for (const c of chunks) {
      if (c.formants) frames.push(...c.formants.frames);
    }
    result.formants = {
      t1: frames[0]?.time ?? first?.t1 ?? 0,
      dt: first?.dt ?? 0,
      frames,
    };
  }

  if (chunks.some((c) => c.harmonicity !== undefined)) {
    const first = chunks.find(
      (c) => c.harmonicity && c.harmonicity.values.length > 0,
    )?.harmonicity;
    const values: (number | null)[] = [];
    for (const c of chunks) {
      if (c.harmonicity) values.push(...c.harmonicity.values);
    }
    result.harmonicity = {
      t1: first?.t1 ?? 0,
      dt: first?.dt ?? 0,
      values,
    };
  }

  if (chunks.some((c) => c.spectrogram !== undefined)) {
    const valid = chunks
      .map((c) => c.spectrogram)
      .filter((s): s is Spectrogram => Boolean(s && s.numberOfTimeFrames > 0));
    if (valid.length > 0) {
      const ref = valid[0]!;
      const nf = ref.numberOfFrequencyBands;
      const totalCols = valid.reduce((s, sg) => s + sg.numberOfTimeFrames, 0);
      const power = new Float64Array(nf * totalCols);
      let maxPower = 0;
      let colOffset = 0;
      for (const sg of valid) {
        const cols = sg.numberOfTimeFrames;
        const bands = Math.min(nf, sg.numberOfFrequencyBands);
        if (sg.maxPower > maxPower) maxPower = sg.maxPower;
        for (let b = 0; b < bands; b++) {
          power.set(
            sg.power.subarray(b * cols, (b + 1) * cols),
            b * totalCols + colOffset,
          );
        }
        colOffset += cols;
      }
      result.spectrogram = {
        t1: ref.t1,
        dt: ref.dt,
        numberOfTimeFrames: totalCols,
        f1: ref.f1,
        df: ref.df,
        numberOfFrequencyBands: nf,
        maxPower,
        power,
      };
    } else {
      result.spectrogram = {
        t1: 0,
        dt: 0,
        numberOfTimeFrames: 0,
        f1: 0,
        df: 0,
        numberOfFrequencyBands: 0,
        maxPower: 0,
        power: new Float64Array(0),
      };
    }
  }

  const mergeFb = (pick: (c: AudioChunkAnalysisResult) => FilterBankMatrix | undefined, fallbackScale: 'mel' | 'bark'): FilterBankMatrix | undefined => {
    const all = chunks.map(pick);
    if (!all.some((x) => x !== undefined)) return undefined;
    const valid = all.filter((x): x is FilterBankMatrix =>
      Boolean(x && x.numberOfTimeFrames > 0),
    );
    if (valid.length === 0) {
      return {
        scale: fallbackScale,
        t1: 0,
        dt: 0,
        numberOfTimeFrames: 0,
        f1: 0,
        df: 0,
        numberOfFilters: 0,
        values: new Float64Array(0),
      };
    }
    const ref = valid[0]!;
    const nf = ref.numberOfFilters;
    const totalCols = valid.reduce((s, fb) => s + fb.numberOfTimeFrames, 0);
    const values = new Float64Array(nf * totalCols);
    values.fill(-300);
    let colOffset = 0;
    for (const fb of valid) {
      const cols = fb.numberOfTimeFrames;
      const bands = Math.min(nf, fb.numberOfFilters);
      for (let b = 0; b < bands; b++) {
        values.set(
          fb.values.subarray(b * cols, (b + 1) * cols),
          b * totalCols + colOffset,
        );
      }
      colOffset += cols;
    }
    return {
      scale: ref.scale,
      t1: ref.t1,
      dt: ref.dt,
      numberOfTimeFrames: totalCols,
      f1: ref.f1,
      df: ref.df,
      numberOfFilters: nf,
      values,
    };
  };

  const melMerged = mergeFb((c) => c.melSpectrogram, 'mel');
  if (melMerged) result.melSpectrogram = melMerged;

  const barkMerged = mergeFb((c) => c.barkSpectrogram, 'bark');
  if (barkMerged) result.barkSpectrogram = barkMerged;

  if (chunks.some((c) => c.mfcc !== undefined)) {
    const first = chunks.find((c) => c.mfcc && c.mfcc.frames.length > 0)?.mfcc;
    const frames = [];
    for (const c of chunks) {
      if (c.mfcc) frames.push(...c.mfcc.frames);
    }
    result.mfcc = {
      t1: frames[0]?.time ?? first?.t1 ?? 0,
      dt: first?.dt ?? 0,
      fminMel: first?.fminMel ?? 0,
      fmaxMel: first?.fmaxMel ?? 0,
      frames,
    };
  }

  if (chunks.some((c) => c.cpps !== undefined)) {
    let dbSum = 0;
    let dbWeight = 0;
    const cepChunks: PowerCepstrogram[] = [];
    for (const c of chunks) {
      if (!c.cpps) continue;
      if (c.cpps.cppsDb !== null && Number.isFinite(c.cpps.cppsDb)) {
        const w = Math.max(c.duration, 1e-6);
        dbSum += c.cpps.cppsDb * w;
        dbWeight += w;
      }
      if (c.cpps.cepstrogram && c.cpps.cepstrogram.numberOfTimeFrames > 0) {
        cepChunks.push(c.cpps.cepstrogram);
      }
    }
    let mergedCep: PowerCepstrogram | null = null;
    if (cepChunks.length > 0) {
      const ref = cepChunks[0]!;
      const nq = ref.numberOfQuefrencyBins;
      const totalCols = cepChunks.reduce((s, p) => s + p.numberOfTimeFrames, 0);
      const power = new Float64Array(nq * totalCols);
      let maxPower = 0;
      let colOffset = 0;
      for (const pc of cepChunks) {
        const cols = pc.numberOfTimeFrames;
        const qBins = Math.min(nq, pc.numberOfQuefrencyBins);
        if (pc.maxPower > maxPower) maxPower = pc.maxPower;
        for (let q = 0; q < qBins; q++) {
          power.set(
            pc.power.subarray(q * cols, (q + 1) * cols),
            q * totalCols + colOffset,
          );
        }
        colOffset += cols;
      }
      mergedCep = {
        t1: ref.t1,
        dt: ref.dt,
        numberOfTimeFrames: totalCols,
        q1: ref.q1,
        dq: ref.dq,
        numberOfQuefrencyBins: nq,
        maxPower,
        power,
      };
    }
    result.cpps = {
      cppsDb: dbWeight > 0 ? dbSum / dbWeight : null,
      cepstrogram: mergedCep,
    };
  }

  if (chunks.some((c) => c.voiceReport !== undefined)) {
    const weightedAvg = (
      pickVal: (vr: VoiceReport) => number | null,
    ): number | null => {
      let sum = 0;
      let wSum = 0;
      for (const c of chunks) {
        if (!c.voiceReport) continue;
        const v = pickVal(c.voiceReport);
        if (v !== null && Number.isFinite(v)) {
          const w = Math.max(c.duration, 1e-6);
          sum += v * w;
          wSum += w;
        }
      }
      return wSum > 0 ? sum / wSum : null;
    };
    const pulses: number[] = [];
    let unvoicedSum = 0;
    let unvoicedWeight = 0;
    let totalBreaks = 0;
    let breakDegSum = 0;
    for (const c of chunks) {
      if (!c.voiceReport) continue;
      pulses.push(...c.voiceReport.pulses);
      const w = Math.max(c.duration, 1e-6);
      unvoicedSum += c.voiceReport.fractionLocallyUnvoiced * w;
      breakDegSum += c.voiceReport.degreeOfVoiceBreaks * w;
      unvoicedWeight += w;
      totalBreaks += c.voiceReport.numberOfVoiceBreaks;
    }
    result.voiceReport = {
      pulses,
      meanPitchHz: weightedAvg((v) => v.meanPitchHz),
      meanHnrDb: weightedAvg((v) => v.meanHnrDb),
      fractionLocallyUnvoiced:
        unvoicedWeight > 0 ? unvoicedSum / unvoicedWeight : 0,
      numberOfVoiceBreaks: totalBreaks,
      degreeOfVoiceBreaks: unvoicedWeight > 0 ? breakDegSum / unvoicedWeight : 0,
      jitter: {
        localRel: weightedAvg((v) => v.jitter.localRel),
        localAbs: weightedAvg((v) => v.jitter.localAbs),
        rap: weightedAvg((v) => v.jitter.rap),
        ppq5: weightedAvg((v) => v.jitter.ppq5),
        ddp: weightedAvg((v) => v.jitter.ddp),
      },
      shimmer: {
        localRel: weightedAvg((v) => v.shimmer.localRel),
        localDb: weightedAvg((v) => v.shimmer.localDb),
        apq3: weightedAvg((v) => v.shimmer.apq3),
        apq5: weightedAvg((v) => v.shimmer.apq5),
        apq11: weightedAvg((v) => v.shimmer.apq11),
        dda: weightedAvg((v) => v.shimmer.dda),
      },
    };
  }

  if (chunks.some((c) => c.spectral !== undefined)) {
    const valid = chunks.filter(
      (c): c is AudioChunkAnalysisResult & { spectral: SpectralAnalysis } =>
        Boolean(c.spectral && c.spectral.ltas.values.length > 0),
    );
    if (valid.length > 0) {
      const ref = valid[0]!.spectral;
      const nBins = ref.ltas.values.length;
      const linearSums = new Float64Array(nBins);
      let totalW = 0;
      let cogSum = 0;
      let cogW = 0;
      for (const c of valid) {
        const w = Math.max(c.duration, 1e-6);
        totalW += w;
        const vals = c.spectral.ltas.values;
        for (let i = 0; i < Math.min(nBins, vals.length); i++) {
          linearSums[i]! += Math.pow(10, (vals[i] ?? -300) / 10) * w;
        }
        if (
          c.spectral.centerOfGravityHz !== null &&
          Number.isFinite(c.spectral.centerOfGravityHz)
        ) {
          cogSum += c.spectral.centerOfGravityHz * w;
          cogW += w;
        }
      }
      const values = new Array<number>(nBins);
      for (let i = 0; i < nBins; i++) {
        const meanE = totalW > 0 ? linearSums[i]! / totalW : 0;
        values[i] = meanE <= 1e-30 ? -300 : 10 * Math.log10(meanE);
      }
      result.spectral = {
        ltas: { f1: ref.ltas.f1, df: ref.ltas.df, values },
        centerOfGravityHz: cogW > 0 ? cogSum / cogW : null,
      };
    }
  }

  return result;
}

/**
 * Stream overlap-save chunked acoustic analyses as an `AsyncGenerator`,
 * emitting progress metadata via `onProgress` / `onChunk` and yielding
 * to the event loop between chunks unless `yieldBetweenChunks: false`.
 */
export async function* streamLongAudio(
  engine: NganEngine,
  samples: SampleArray,
  sampleRate: number,
  options: LongAudioAnalysisOptions = {},
): AsyncGenerator<AudioChunkAnalysisResult, void, unknown> {
  if (options.signal?.aborted) {
    throw createAbortError();
  }
  const totalSamples = samples.length;
  const descriptors = planAudioChunks(totalSamples, sampleRate, options);
  const totalDurationSeconds = sampleRate > 0 ? totalSamples / sampleRate : 0;
  const tStart = performance.now();

  for (const desc of descriptors) {
    if (options.signal?.aborted) {
      throw createAbortError();
    }
    const chunkResult = analyzeAudioChunk(
      engine,
      samples,
      sampleRate,
      desc,
      options,
    );
    const processedSamples = desc.coreEndSample;
    const processedDurationSeconds =
      sampleRate > 0 ? processedSamples / sampleRate : 0;
    const percent =
      totalSamples > 0 ? (processedSamples / totalSamples) * 100 : 100;
    const elapsedMs = performance.now() - tStart;
    const estimatedRemainingMs =
      processedSamples > 0 && processedSamples < totalSamples
        ? elapsedMs * ((totalSamples - processedSamples) / processedSamples)
        : 0;

    const progress: LongAudioProgress = {
      chunkIndex: desc.chunkIndex,
      totalChunks: desc.totalChunks,
      chunkStartTime: desc.coreStartTime,
      chunkEndTime: desc.coreEndTime,
      processedSamples,
      totalSamples,
      processedDurationSeconds,
      totalDurationSeconds,
      percent,
      elapsedMs,
      estimatedRemainingMs,
    };

    options.onProgress?.(progress);
    options.onChunk?.(chunkResult, progress);
    yield chunkResult;

    if (
      options.yieldBetweenChunks !== false &&
      desc.chunkIndex + 1 < desc.totalChunks
    ) {
      await yieldToEventLoop();
    }
  }
}

/**
 * Analyze long audio recordings using overlap-save chunking with progress
 * reporting (`onProgress`, `onChunk`), optional cancellation (`AbortSignal`),
 * and stitched full-recording tiers.
 */
export async function analyzeLongAudio(
  engine: NganEngine,
  samples: SampleArray,
  sampleRate: number,
  options: LongAudioAnalysisOptions = {},
): Promise<LongAudioAnalysisResult> {
  const chunks: AudioChunkAnalysisResult[] = [];
  for await (const chunk of streamLongAudio(engine, samples, sampleRate, options)) {
    chunks.push(chunk);
  }
  const totalDuration = sampleRate > 0 ? samples.length / sampleRate : 0;
  if (options.mergeResults === false) {
    return {
      sampleRate,
      duration: totalDuration,
      totalChunks: chunks.length,
      chunks,
    };
  }
  return mergeChunkAnalyses(chunks, sampleRate, totalDuration);
}
