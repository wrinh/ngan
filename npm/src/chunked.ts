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
  VoiceTotals,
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

/** @internal An un-emphasized analysis signal on its target sampling grid. */
export type PreparedRate = { rate: number; samples: Float64Array };

/** @internal Use the global FFT on recordings that fit one bounded plan.
 * For longer inputs keep the FFT and temporary buffers local to the padded
 * slice. Never allocate a recording-sized FFT for multi-hour streaming. */
export function chunkRates(n: number, fs: number, opts: LongAudioAnalysisOptions, chunks: number) {
  if (chunks <= 1 || n + 2000 > 2 ** 20) return [];
  const rates = new Set<number>();
  const formants = resolveOpt<FormantOptions>(opts.formants, true);
  const cpps = resolveOpt<CppsOptions>(opts.cpps, false);
  for (const rate of [
    formants && 2 * (formants.maxFormantFreq ?? 5500),
    cpps && 2 * (cpps.maximumFrequency ?? 5000),
  ]) {
    if (rate && rate > 0 && rate < fs) rates.add(rate);
  }
  return Array.from(rates);
}

/** @internal Worker messages transfer only the subrange used by this chunk. */
export function sliceRates(rates: PreparedRate[], d: AudioChunkDescriptor): PreparedRate[] {
  return rates.map(({ rate, samples }) => ({
    rate, samples: samples.slice(Math.round(d.sliceStartTime * rate), Math.round(d.sliceEndTime * rate)),
  }));
}

/**
 * Plan overlap-save sample/time chunks for arbitrarily long audio so
 * frame windows and Viterbi pitch/formant trackers stay accurate across
 * chunk boundaries.
 */
export function planAudioChunks(
  totalSamples: number,
  sampleRate: number,
  options: LongAudioAnalysisOptions = {},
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
    windowPadding(options, sampleRate),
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
      totalSamples,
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

type Matrix = Spectrogram | FilterBankMatrix | PowerCepstrogram;
type MatrixKey = keyof NonNullable<AudioChunkAnalysisResult['columnEdges']>;

function matrixRows(m: Matrix): number {
  if ('numberOfFilters' in m) return m.numberOfFilters;
  if ('numberOfQuefrencyBins' in m) return m.numberOfQuefrencyBins;
  return m.numberOfFrequencyBands;
}

function fromPower(value: number, db: boolean): number {
  return db ? (value <= 1e-30 ? -300 : 10 * Math.log10(value)) : value;
}

function toPower(value: number, db: boolean): number {
  return db ? Math.pow(10, value / 10) : value;
}

function withColumns<T extends Matrix>(
  m: T, t1: number, dt: number, cols: number, data: Float64Array,
): T {
  const meta = { ...m, t1, dt, numberOfTimeFrames: cols };
  if ('values' in m) return { ...meta, values: data };
  let maxPower = 0;
  for (let i = 0; i < data.length; i++) {
    if (data[i]! > maxPower) maxPower = data[i]!;
  }
  return { ...meta, power: data, maxPower };
}

// Apply the same power-of-two stride as the WASM readout, but anchor it
// to the recording's first frame. A core owns each group that starts in it.
// Forward at most one leading partial sum per row to finish the previous
// core's last column, even if the stride spans several entire chunks.
function trimMatrix<T extends Matrix>(
  m: T,
  key: MatrixKey,
  descriptor: AudioChunkDescriptor,
  chunk: AudioChunkAnalysisResult,
  maxColumns: number | undefined,
  fullDuration: number,
  window: number,
  recordSize: boolean,
): T {
  if (descriptor.totalChunks === 1) return m;
  const { dt, numberOfTimeFrames: nt } = m;
  const { start, end, firstTime } = findCoreColumnRange(
    nt, m.t1, dt, descriptor.sliceStartTime, chunk.startTime, chunk.endTime,
    chunk.chunkIndex === chunk.totalChunks - 1,
  );
  const rows = matrixRows(m);
  const db = 'values' in m;
  const src = db ? m.values : m.power;
  let stride = 1;
  let leading = 0;
  const total = dt > 0 ? Math.floor((fullDuration - window) / dt) + 1 : 0;
  if (maxColumns && maxColumns >= 1) {
    while (total > Math.floor(maxColumns) * stride) stride *= 2;
    if (firstTime !== null && stride > 1) {
      const origin = fullDuration / 2 - total * dt / 2 + dt / 2;
      const index = Math.round((firstTime - origin) / dt);
      leading = Math.min(end - start, (stride - index % stride) % stride);
    }
  }

  const first = start + leading;
  const cols = Math.ceil((end - first) / stride);
  const data = new Float64Array(rows * cols);
  const prefix = new Float64Array(leading ? rows : 0);
  for (let row = 0; row < rows; row++) {
    const base = row * nt;
    if (stride === 1) {
      data.set(src.subarray(base + first, base + end), row * cols);
      continue;
    }
    for (let i = start; i < first; i++) {
      prefix[row]! += toPower(src[base + i]!, db);
    }
    for (let col = 0; col < cols; col++) {
      const lo = first + col * stride;
      const hi = Math.min(end, lo + stride);
      let power = 0;
      for (let i = lo; i < hi; i++) power += toPower(src[base + i]!, db);
      data[row * cols + col] = fromPower(power / (hi - lo), db);
    }
  }
  if (stride > 1 || recordSize) {
    (chunk.columnEdges ??= {})[key] = {
      totalColumns: Math.ceil(total / stride),
      leading, prefix, lastCount: cols ? end - first - (cols - 1) * stride : 0,
    };
  }
  const t1 = cols ? firstTime! + leading * dt : chunk.startTime;
  return withColumns(m, t1, dt * stride, cols, data);
}

// One writer handles both collected chunks and an ordered stream. Only the
// final band-major matrix and the previous partial column count stay live.
class MatrixWriter<T extends Matrix> {
  private ref?: T;
  private data?: Float64Array;
  private offset = 0;
  private lastCount = 0;

  constructor(private key: MatrixKey, private total?: number) {}

  append(chunk: AudioChunkAnalysisResult, m: T | null | undefined): void {
    if (!m) return;
    const cols = m.numberOfTimeFrames;
    const edge = chunk.columnEdges?.[this.key];
    if (!this.data) {
      if (!cols || (this.total === undefined && chunk.totalChunks === 1)) {
        this.ref ??= m;
        return;
      }
      this.total ??= edge?.totalColumns;
      if (!this.total) throw new RangeError(`Missing ${this.key} recording length`);
      this.data = new Float64Array(matrixRows(m) * this.total);
      // Keep only the metadata. Holding m here would retain the first chunk.
      this.ref = withColumns(m, m.t1, m.dt, 0, new Float64Array());
    }
    const ref = this.ref!;
    const total = this.total!;
    const rows = matrixRows(ref);
    if (edge?.leading && this.offset > 0) {
      const count = this.lastCount + edge.leading;
      const db = 'values' in ref;
      for (let row = 0; row < rows; row++) {
        const i = row * total + this.offset - 1;
        const sum = toPower(this.data[i]!, db) * this.lastCount + edge.prefix[row]!;
        this.data[i] = fromPower(sum / count, db);
      }
      this.lastCount = count;
    }
    if (!cols) return;
    if (matrixRows(m) !== rows || m.dt !== ref.dt || this.offset + cols > total ||
        Math.abs(m.t1 - (ref.t1 + this.offset * ref.dt)) > 1e-8) {
      throw new RangeError(`Cannot merge incompatible ${this.key} frame grids`);
    }
    const src = 'values' in m ? m.values : m.power;
    for (let row = 0; row < rows; row++) {
      this.data.set(src.subarray(row * cols, (row + 1) * cols), row * total + this.offset);
    }
    this.offset += cols;
    this.lastCount = edge?.lastCount ?? 1;
  }

  finish(): T | undefined {
    if (!this.data) return this.ref;
    if (this.offset !== this.total) throw new RangeError(`Incomplete ${this.key} frame grid`);
    const ref = this.ref!;
    return withColumns(ref, ref.t1, ref.dt, this.offset, this.data);
  }
}

function mergeMatrix<T extends Matrix>(
  chunks: AudioChunkAnalysisResult[],
  key: MatrixKey,
  pick: (chunk: AudioChunkAnalysisResult) => T | null | undefined,
): T | undefined {
  const total = chunks.reduce((n, c) => n + (pick(c)?.numberOfTimeFrames ?? 0), 0);
  const writer = new MatrixWriter<T>(key, total);
  for (const c of chunks) writer.append(c, pick(c));
  return writer.finish();
}

/** @internal Collect an ordered stream without retaining per-chunk matrices. */
export async function mergeChunkStream(
  stream: AsyncIterable<AudioChunkAnalysisResult>,
  sampleRate: number,
  duration: number,
): Promise<LongAudioAnalysisResult> {
  const sg = new MatrixWriter<Spectrogram>('spectrogram');
  const mel = new MatrixWriter<FilterBankMatrix>('melSpectrogram');
  const bark = new MatrixWriter<FilterBankMatrix>('barkSpectrogram');
  const cep = new MatrixWriter<PowerCepstrogram>('cepstrogram');
  const tiers: AudioChunkAnalysisResult[] = [];
  for await (const chunk of stream) {
    // Leave objects already passed to onChunk untouched.
    const { spectrogram, melSpectrogram, barkSpectrogram, cpps, columnEdges, ...rest } = chunk;
    sg.append(chunk, spectrogram);
    mel.append(chunk, melSpectrogram);
    bark.append(chunk, barkSpectrogram);
    cep.append(chunk, cpps?.cepstrogram);
    tiers.push(cpps ? { ...rest, cpps: { cppsDb: cpps.cppsDb, cepstrogram: null } } : rest);
  }
  const result = mergeChunkAnalyses(tiers, sampleRate, duration);
  result.chunks = [];
  const spectrogram = sg.finish();
  const melSpectrogram = mel.finish();
  const barkSpectrogram = bark.finish();
  if (spectrogram) result.spectrogram = spectrogram;
  if (melSpectrogram) result.melSpectrogram = melSpectrogram;
  if (barkSpectrogram) result.barkSpectrogram = barkSpectrogram;
  if (result.cpps) result.cpps.cepstrogram = cep.finish() ?? null;
  return result;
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

// Match analysis/perturbation.mbt voice_breaks. Only internal gaps count as
// breaks, but long leading and trailing gaps also contribute to the degree.
function voiceBreaks(pulses: number[], start: number, end: number, period: number) {
  let count = 0;
  let duration = 0;
  if (pulses.length < 2) {
    return { numberOfVoiceBreaks: 0, degreeOfVoiceBreaks: end > start ? 1 : 0 };
  }
  for (let i = 1; i < pulses.length; i++) {
    const gap = pulses[i]! - pulses[i - 1]!;
    if (gap > period) {
      count++;
      duration += gap;
    }
  }
  const leading = pulses[0]! - start;
  const trailing = end - pulses[pulses.length - 1]!;
  if (leading > period) duration += leading;
  if (trailing > period) duration += trailing;
  return {
    numberOfVoiceBreaks: count,
    degreeOfVoiceBreaks: end > start ? Math.min(1, duration / (end - start)) : 0,
  };
}

function mergeVoiceReports(chunks: AudioChunkAnalysisResult[], duration: number): VoiceReport {
  const pulses: number[] = [];
  const stats: VoiceTotals[] = [];
  const period = chunks.find(c => c.voiceBreakPeriod !== undefined)?.voiceBreakPeriod ?? 1.25 / 75;
  let legacy = false;
  for (const c of chunks) {
    if (!c.voiceReport) continue;
    if (c.voiceTotals) stats.push(c.voiceTotals);
    else legacy = true;

    // Independent pulse searches can anchor on opposite extrema. At a
    // seam only, reject a double detection closer than 0.8 cycles on
    // both local grids. Never infer a period from a voice break.
    const next = c.voiceReport.pulses;
    const n = pulses.length;
    const left = n > 1 ? pulses[n - 1]! - pulses[n - 2]! : Infinity;
    const right = c.firstPulsePeriod ?? Infinity;
    const duplicate = next.length > 0 && left <= period && right <= period &&
      next[0]! - pulses[n - 1]! < 0.8 * Math.min(left, right);
    for (let i = duplicate ? 1 : 0; i < next.length; i++) pulses.push(next[i]!);
  }
  if (!legacy) return summarizeVoice(stats, pulses, 0, duration, period);

  // Saved chunks and older WASM binaries may lack observation counts.
  const average = (pick: (v: VoiceReport) => number | null): number | null => {
    let sum = 0, weight = 0;
    for (const c of chunks) {
      if (!c.voiceReport) continue;
      const v = pick(c.voiceReport);
      if (v !== null && Number.isFinite(v)) {
        const w = Math.max(c.duration, 1e-6);
        sum += v * w;
        weight += w;
      }
    }
    return weight ? sum / weight : null;
  };
  return {
    pulses,
    meanPitchHz: average(v => v.meanPitchHz),
    meanHnrDb: average(v => v.meanHnrDb),
    fractionLocallyUnvoiced: average(v => v.fractionLocallyUnvoiced) ?? 0,
    ...voiceBreaks(pulses, 0, duration, period),
    jitter: {
      localRel: average(v => v.jitter.localRel),
      localAbs: average(v => v.jitter.localAbs),
      rap: average(v => v.jitter.rap),
      ppq5: average(v => v.jitter.ppq5),
      ddp: average(v => v.jitter.ddp),
    },
    shimmer: {
      localRel: average(v => v.shimmer.localRel),
      localDb: average(v => v.shimmer.localDb),
      apq3: average(v => v.shimmer.apq3),
      apq5: average(v => v.shimmer.apq5),
      apq11: average(v => v.shimmer.apq11),
      dda: average(v => v.shimmer.dda),
    },
  };
}

// Each numerator has its own population. In particular the denominator
// for APQ is the tier's mean amplitude, not the number of accepted APQ
// neighbourhoods. Overlap is used to test neighbours but never as weight.
function summarizeVoice(
  stats: VoiceTotals[], pulses: number[], start: number, end: number, period: number,
): VoiceReport {
  const totals = (key: Exclude<keyof VoiceTotals, 'frames' | 'start' | 'end' | 'trailing'>) => {
    let sum = 0, count = 0;
    for (const core of stats) {
      sum += core[key][0];
      count += core[key][1];
    }
    return { value: count ? sum / count : null, count };
  };
  const divide = (value: number | null, by: number | null) =>
    value !== null && by !== null && by > 0 ? value / by : null;
  const triple = (value: number | null) => value === null ? null : value * 3;
  const pitch = totals('pitch');
  const frames = stats.reduce((n, x) => n + x.frames, 0);
  const meanPeriod = totals('period').value;
  // Praat omits only the final amplitude of the entire tier. Carry a
  // slice's last point across any number of completely silent chunks.
  let ampSum = 0, ampCount = 0, pending = 0;
  for (const core of stats) {
    const [sum, count] = core.amplitude;
    if (!count && !core.trailing) continue;
    ampSum += sum + pending;
    ampCount += count + (pending > 0 ? 1 : 0);
    pending = core.trailing;
  }
  const amplitude = ampCount ? ampSum / ampCount : null;
  const localAbs = totals('jitter').value;
  const rap = divide(totals('rap').value, meanPeriod);
  const apq3 = divide(totals('apq3').value, amplitude);
  return {
    pulses,
    meanPitchHz: pitch.value,
    meanHnrDb: totals('hnr').value,
    fractionLocallyUnvoiced: frames > 0 ? (frames - pitch.count) / frames : 1,
    ...voiceBreaks(pulses, start, end, period),
    jitter: {
      localAbs, localRel: divide(localAbs, meanPeriod), rap,
      ppq5: divide(totals('ppq5').value, meanPeriod), ddp: triple(rap),
    },
    shimmer: {
      localRel: divide(totals('shimmer').value, amplitude),
      localDb: totals('db').value, apq3,
      apq5: divide(totals('apq5').value, amplitude),
      apq11: divide(totals('apq11').value, amplitude), dda: triple(apq3),
    },
  };
}

function trimVoiceReport(
  vr: VoiceReport,
  offset: number,
  coreStart: number,
  coreEnd: number,
  isLast: boolean,
  period: number,
): VoiceReport {
  const pulses: number[] = [];
  for (const p of vr.pulses) {
    const t = offset + p;
    if (inCoreWindow(t, coreStart, coreEnd, isLast)) {
      pulses.push(t);
    }
  }
  return { ...vr, pulses, ...voiceBreaks(pulses, coreStart, coreEnd, period) };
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

// Even when the requested tracking overlap is zero, each core frame needs
// enough input on both sides to cover its physical analysis window.
function windowPadding(options: LongAudioAnalysisOptions, sampleRate: number): number {
  const intensity = resolveOpt<IntensityOptions>(options.intensity, true);
  const pitch = resolveOpt<PitchOptions>(options.pitch, true);
  const formants = resolveOpt<FormantOptions>(options.formants, true);
  const hnr = resolveOpt<HarmonicityOptions>(options.harmonicity, false);
  const voice = resolveOpt<VoiceReportOptions>(options.voiceReport, false);
  const cpps = resolveOpt<CppsOptions>(options.cpps, false);
  let seconds = 0;
  // Praat's forward CC template starts at the sample at or just before
  // the physical left edge. Allow one extra sample when slicing the core.
  const ccPadding = 1 / sampleRate;
  if (intensity) seconds = Math.max(seconds, 3.2 / (intensity.minPitch || 100) + 1 / sampleRate);
  if (pitch) {
    const filtered = pitch.method === 'filtered_ac';
    const periods = pitch.method === 'cc' ? 1 : filtered && pitch.veryAccurate ? 3 : 1.5;
    seconds = Math.max(seconds, periods / (pitch.pitchFloor || (filtered ? 50 : 75))
      + (pitch.method === 'cc' ? ccPadding : 0));
  }
  if (hnr) {
    const cc = hnr.method === 'cc';
    const periods = cc ? Math.max(1, ((hnr.periodsPerWindow ?? 1) + 1) / 2) : hnr.periodsPerWindow ?? 4.5;
    seconds = Math.max(seconds, periods / (hnr.minPitch || 75) + (cc ? ccPadding : 0));
  }
  // APQ11 needs five neighbours, one more pulse to estimate their RMS,
  // and enough context to place the outer pulse in a voiced interval.
  if (voice) seconds = Math.max(seconds, 11 / (voice.pitchFloor || 75));
  // Include the sinc kernel and the preceding pre-emphasis sample.
  function includeResampledWindow(half: number, rate: number) {
    if (!(rate > 0)) return;
    const taps = rate === sampleRate ? 0 : 50 / sampleRate;
    seconds = Math.max(seconds, half + taps + 2 / rate);
  }
  if (formants) {
    includeResampledWindow(formants.windowLength ?? 0.025, 2 * (formants.maxFormantFreq ?? 5500));
  }
  if (cpps) {
    includeResampledWindow(3 / (cpps.pitchFloor || 60)
      + 0.5 * Math.max(0, cpps.timeAveragingWindow ?? 0.02) + (cpps.timeStep ?? 0.002),
      2 * (cpps.maximumFrequency ?? 5000));
  }
  for (const opt of [options.melSpectrogram, options.barkSpectrogram, options.mfcc]) {
    if (opt) seconds = Math.max(seconds, opt === true ? 0.015 : opt.windowLength ?? 0.015);
  }
  const sg = resolveOpt<SpectrogramOptions>(options.spectrogram, false);
  if (sg) seconds = Math.max(seconds, sg.windowLength ?? 0.005);
  return Math.ceil(seconds * sampleRate);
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
  prepared: PreparedRate[] = [],
): AudioChunkAnalysisResult {
  engine.writeSamples(slice);

  const offset = descriptor.sliceStartTime;
  if (descriptor.totalChunks > 1 && descriptor.totalSamples !== undefined) {
    engine.exports.begin_chunk?.(sampleRate, offset, descriptor.totalSamples / sampleRate);
  }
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
    // Voice breaks use a fixed 1.25 factor, independent of the jitter filter.
    out.voiceBreakPeriod = 1.25 / (vrOpts.pitchFloor || 75);
    const { coreStartTime: start, coreEndTime: end } = descriptor;
    if (typeof engine.exports.analyze_voice_chunk_json === 'function') {
      const core = engine.analyzeVoiceCore(sampleRate, vrOpts, start - offset, end - offset);
      out.voiceTotals = core.totals;
      const pulses: number[] = [];
      let previous: number | undefined;
      for (const p of core.pulses) {
        const t = p + offset;
        if (inCoreWindow(t, start, end, isLast)) {
          if (!pulses.length && previous !== undefined) out.firstPulsePeriod = p - previous;
          pulses.push(t);
        }
        previous = p;
      }
      out.voiceReport = summarizeVoice([core.totals], pulses, start, end, out.voiceBreakPeriod);
    } else {
      out.voiceReport = trimVoiceReport(engine.analyzeActiveVoiceReport(sampleRate, vrOpts),
        offset, start, end, isLast, out.voiceBreakPeriod);
    }
  }

  const total = descriptor.totalSamples ?? slice.length;
  const recordSize = options.retainChunks === false && options.mergeResults !== false;
  function nativeOptions<T extends { maxTimeColumns?: number }>(opts: T) {
    return descriptor.totalChunks === 1 ? opts : { ...opts, maxTimeColumns: 0 };
  }
  const sgOpts = resolveOpt<SpectrogramOptions>(options.spectrogram, false);
  if (sgOpts) {
    out.spectrogram = trimMatrix(
      engine.analyzeActiveSpectrogram(sampleRate, nativeOptions(sgOpts)),
      'spectrogram', descriptor, out, sgOpts.maxTimeColumns,
      total * (1 / sampleRate), 2 * (sgOpts.windowLength ?? 0.005), recordSize,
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
  for (const [key, opts] of [
    ['melSpectrogram', melOpts], ['barkSpectrogram', barkOpts],
  ] as const) {
    if (!opts) continue;
    const native = nativeOptions(opts);
    const fb = key === 'melSpectrogram'
      ? engine.analyzeActiveMelSpectrogram(sampleRate, native)
      : engine.analyzeActiveBarkSpectrogram(sampleRate, native);
    const window = 2 * (opts.windowLength ?? 0.015);
    out[key] = trimMatrix(fb, key, descriptor, out, opts.maxTimeColumns,
      total * (1 / sampleRate), window, recordSize);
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

  // Analyze on a shared target grid if a whole-recording lowpass is
  // available. The padded sample preceding each core supplies pre-emphasis.
  let activeRate = sampleRate;
  function selectRate(target: number) {
    const input = prepared.find(p => p.rate === target);
    const rate = input?.rate ?? sampleRate;
    if (rate !== activeRate) {
      engine.writeSamples(input?.samples ?? slice);
      if (input) engine.exports.begin_resampled_chunk(rate, offset, total / sampleRate);
      else engine.exports.begin_chunk(rate, offset, total / sampleRate);
      activeRate = rate;
    }
    return rate;
  }
  const formantOpts = resolveOpt<FormantOptions>(options.formants, true);
  if (formantOpts) {
    const rate = selectRate(2 * (formantOpts.maxFormantFreq ?? 5500));
    out.formants = trimFormants(
      engine.analyzeActiveFormants(rate, formantOpts), offset, out.startTime, out.endTime, isLast,
    );
  }
  const cppsOpts = resolveOpt<CppsOptions>(options.cpps, false);
  if (cppsOpts) {
    const core: { start: number; end: number; count?: number } = {
      start: out.startTime - offset, end: out.endTime - offset,
    };
    const rate = 2 * (cppsOpts.maximumFrequency ?? 5000);
    const raw = engine.analyzeActiveCpps(selectRate(rate), nativeOptions(cppsOpts), core);
    if (core.count !== undefined) out.cppCount = core.count;
    const window = 6 / (cppsOpts.pitchFloor ?? 60);
    out.cpps = {
      cppsDb: raw.cppsDb,
      cepstrogram: raw.cepstrogram
        ? trimMatrix(raw.cepstrogram, 'cepstrogram', descriptor, out,
            cppsOpts.maxTimeColumns, Math.round((total / sampleRate) * rate) * (1 / rate), window, recordSize)
        : null,
    };
  }
  const spectralOpts = resolveOpt<SpectralOptions>(options.spectral, false);
  if (spectralOpts) {
    // A spectrum is for the entire input buffer. Exclude tracking margins
    // before the FFT so overlap cannot double-count a loud transient.
    const start = descriptor.coreStartSample - descriptor.sliceStartSample;
    const end = descriptor.coreEndSample - descriptor.sliceStartSample;
    if (activeRate !== sampleRate || start !== 0 || end !== slice.length) {
      engine.writeSamples(sliceSamples(slice, start, end));
    }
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
  rates: PreparedRate[] = [],
): AudioChunkAnalysisResult {
  const slice = sliceSamples(
    samples,
    descriptor.sliceStartSample,
    descriptor.sliceEndSample,
  );
  return analyzeAudioChunkSlice(engine, slice, sampleRate, {
    ...descriptor, totalSamples: samples.length,
  }, options, sliceRates(rates, descriptor));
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

  const sg = mergeMatrix(chunks, 'spectrogram', c => c.spectrogram);
  if (sg) result.spectrogram = sg;
  const mel = mergeMatrix(chunks, 'melSpectrogram', c => c.melSpectrogram);
  if (mel) result.melSpectrogram = mel;
  const bark = mergeMatrix(chunks, 'barkSpectrogram', c => c.barkSpectrogram);
  if (bark) result.barkSpectrogram = bark;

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
    // Never mix seconds with frame counts when joining saved chunks
    // from both old and new engines.
    const useCounts = chunks.every(c => !c.cpps || c.cppCount !== undefined);
    for (const c of chunks) {
      if (!c.cpps) continue;
      if (c.cpps.cppsDb !== null && Number.isFinite(c.cpps.cppsDb)) {
        const w = useCounts ? c.cppCount! : Math.max(c.duration, 1e-6);
        dbSum += c.cpps.cppsDb * w;
        dbWeight += w;
      }
    }
    result.cpps = {
      cppsDb: dbWeight > 0 ? dbSum / dbWeight : null,
      cepstrogram: mergeMatrix(chunks, 'cepstrogram', c => c.cpps?.cepstrogram) ?? null,
    };
  }

  if (chunks.some(c => c.voiceReport)) {
    result.voiceReport = mergeVoiceReports(chunks, totalDuration);
  }

  if (chunks.some((c) => c.spectral !== undefined)) {
    const valid = chunks.filter(
      (c): c is AudioChunkAnalysisResult & { spectral: SpectralAnalysis } =>
        c.spectral !== undefined,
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
          // Older WASM exports lack the FFT denominator. Use integrated LTAS
          // energy as a fallback for their full-band, power-weighted centroid.
          const weight = c.spectral.centerOfGravityWeight ??
            w * vals.reduce((sum, db) => sum + Math.pow(10, db / 10), 0);
          cogSum += c.spectral.centerOfGravityHz * weight;
          cogW += weight;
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
        centerOfGravityWeight: cogW,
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

  const rates = engine.prepareChunkRates(samples, sampleRate,
    chunkRates(totalSamples, sampleRate, options, descriptors.length));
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
      rates,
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
  const totalDuration = sampleRate > 0 ? samples.length / sampleRate : 0;
  const stream = streamLongAudio(engine, samples, sampleRate, options);
  if (options.retainChunks === false && options.mergeResults !== false) {
    return mergeChunkStream(stream, sampleRate, totalDuration);
  }
  const chunks: AudioChunkAnalysisResult[] = [];
  for await (const chunk of stream) chunks.push(chunk);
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
