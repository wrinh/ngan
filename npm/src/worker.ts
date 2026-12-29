// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import { chunkRates, mergeChunkAnalyses, mergeChunkStream, planAudioChunks, sliceRates, type PreparedRate } from './chunked.js';
import { compileNganWasmModule, resolveWasmBytes } from './loader.js';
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
  MultiAnalysisOptions,
  MultiAnalysisResult,
  NganWorkerOptions,
  PitchOptions,
  PitchTier,
  PsolaOptions,
  SampleArray,
  SegmentSummary,
  SpectralAnalysis,
  SpectralOptions,
  Spectrogram,
  SpectrogramOptions,
  TextGridAnalysisOptions,
  VoiceReport,
  VoiceReportOptions,
  WasmSource,
  WorkerLike,
} from './types.js';

type WorkerResponse =
  | { type: 'ready'; id: number }
  | { type: 'result'; id: number; result: unknown }
  | {
      type: 'progress';
      id: number;
      progress: LongAudioProgress;
      chunk?: AudioChunkAnalysisResult;
    }
  | { type: 'done'; id: number }
  | {
      type: 'error';
      id: number;
      error: { name: string; message: string };
    };

interface QueuedTask {
  id: number;
  message: Record<string, unknown>;
  transfer?: Transferable[];
  resolve: (value: any) => void;
  reject: (reason: unknown) => void;
  cancelled: boolean;
  signal?: AbortSignal;
  detachAbort?: () => void;
}

interface WorkerSlot {
  readonly index: number;
  readonly worker: WorkerLike;
  busy: boolean;
  dead: boolean;
  deathError: Error | null;
  activeTask: QueuedTask | null;
  detachListener: () => void;
}

function createAbortError(message = 'Long-audio analysis aborted'): Error {
  const err = new Error(message);
  err.name = 'AbortError';
  return err;
}

function reconstructError(payload: { name: string; message: string }): Error {
  const err = new Error(payload.message);
  err.name = payload.name || 'Error';
  return err;
}

async function detectDefaultPoolSize(): Promise<number> {
  if (
    typeof navigator !== 'undefined' &&
    typeof navigator.hardwareConcurrency === 'number' &&
    navigator.hardwareConcurrency > 0
  ) {
    return Math.max(1, Math.min(4, Math.floor(navigator.hardwareConcurrency)));
  }
  const g = globalThis as unknown as {
    process?: { versions?: { node?: string } };
  };
  if (typeof g.process?.versions?.node === 'string') {
    try {
      const spec = 'node:' + 'os';
      const osMod = (await import(/* @vite-ignore */ spec)) as {
        availableParallelism?: () => number;
        cpus?: () => unknown[];
      };
      const cores =
        typeof osMod.availableParallelism === 'function'
          ? osMod.availableParallelism()
          : (osMod.cpus?.().length ?? 2);
      if (cores > 0) {
        return Math.max(1, Math.min(4, Math.floor(cores)));
      }
    } catch {
      // Fallback below
    }
  }
  return 2;
}

async function spawnDefaultWorker(
  workerUrl?: string | URL,
): Promise<WorkerLike> {
  const url = workerUrl ?? new URL('./worker-entry.js', import.meta.url);
  if (typeof Worker !== 'undefined') {
    return new Worker(url, { type: 'module' }) as unknown as WorkerLike;
  }
  const g = globalThis as unknown as {
    process?: { versions?: { node?: string }; execArgv?: string[] };
  };
  if (typeof g.process?.versions?.node === 'string') {
    const spec = 'node:' + 'worker_threads';
    const wt = (await import(/* @vite-ignore */ spec)) as {
      Worker: new (
        filename: string | URL,
        options?: { execArgv?: string[] },
      ) => WorkerLike;
    };
    const rawExecArgv = g.process.execArgv ?? [];
    const hasInputType = rawExecArgv.some(
      (a) => a === '--input-type' || a.startsWith('--input-type='),
    );
    return hasInputType ? new wt.Worker(url, { execArgv: [] }) : new wt.Worker(url);
  }
  throw new Error(
    'No Web Worker or Node.js worker_threads implementation available.',
  );
}

interface PreparedWasmInit {
  compiledModule: WebAssembly.Module | null;
  rawBytes: Uint8Array | null;
}

async function prepareWasmInit(
  source?: WasmSource,
): Promise<PreparedWasmInit> {
  try {
    const compiledModule = await compileNganWasmModule(source);
    return { compiledModule, rawBytes: null };
  } catch (err) {
    // If compiling failed because the runtime does not support WasmGC here
    // (or source is custom), fall back to forwarding bytes so the worker reports
    // the exact error or handles custom loading.
    if (source instanceof WebAssembly.Module) {
      return { compiledModule: source, rawBytes: null };
    }
    try {
      const buf = await resolveWasmBytes(source);
      const rawBytes =
        buf instanceof ArrayBuffer
          ? new Uint8Array(buf)
          : new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
      return { compiledModule: null, rawBytes };
    } catch {
      throw err;
    }
  }
}

function makeWorkerInitPayload(
  prepared: PreparedWasmInit,
  forceBytes: boolean,
): { payload: WasmSource | ArrayBuffer; transfer: Transferable[] } {
  if (!forceBytes && prepared.compiledModule) {
    return { payload: prepared.compiledModule, transfer: [] };
  }
  if (prepared.rawBytes) {
    const copy = new Uint8Array(prepared.rawBytes.byteLength);
    copy.set(prepared.rawBytes);
    return { payload: copy.buffer, transfer: [copy.buffer] };
  }
  throw new Error('No WebAssembly bytes available for worker fallback init.');
}

function copyChunkSlice(
  samples: SampleArray,
  start: number,
  end: number,
): { slice: Float32Array | Float64Array; transfer: Transferable[] } {
  if (samples instanceof Float32Array) {
    const copy = samples.slice(start, end);
    return { slice: copy, transfer: [copy.buffer] };
  }
  if (samples instanceof Float64Array) {
    const copy = samples.slice(start, end);
    return { slice: copy, transfer: [copy.buffer] };
  }
  const len = Math.max(0, end - start);
  const copy = new Float64Array(len);
  for (let i = 0; i < len; i++) {
    copy[i] = samples[start + i] ?? 0;
  }
  return { slice: copy, transfer: [copy.buffer] };
}

function canShareFormantCppsPreprocess(
  sampleRate: number,
  formantsOpt: boolean | FormantOptions,
  cppsOpt: boolean | CppsOptions,
): boolean {
  const fOpts = typeof formantsOpt === 'object' ? formantsOpt : {};
  const cOpts = typeof cppsOpt === 'object' ? cppsOpt : {};
  const formantTargetFs = 2.0 * (fOpts.maxFormantFreq ?? 5500.0);
  const cppsMaxFreq = cOpts.maximumFrequency ?? 5000.0;
  const cppsTargetFs = 2.0 * Math.min(cppsMaxFreq, 0.5 * sampleRate);
  const scale = Math.max(1.0, formantTargetFs, cppsTargetFs);
  return Math.abs(formantTargetFs - cppsTargetFs) <= 1e-9 * scale;
}

/**
 * Partition a `MultiAnalysisOptions` request into dependency-aware groups:
 * - Analyses that share intermediate results are kept in the same group so
 *   a single worker computes and reuses the WASM intermediate cache with zero
 *   redundant work or cross-worker serialization:
 *     - `pitch` + `harmonicity` + `voiceReport`
 *     - `formants` + `cpps` (when their target resampling rates match)
 *     - `melSpectrogram` + `barkSpectrogram` + `mfcc`
 * - Independent groups are returned separately so the Worker Pool executes
 *   them in parallel across CPU cores.
 */
function partitionAnalysisGroups(
  sampleRate: number,
  options: MultiAnalysisOptions,
): MultiAnalysisOptions[] {
  const groups: MultiAnalysisOptions[] = [];

  // 1. Voice/Pitch group: pitch + harmonicity + voiceReport share PitchTier,
  //    HarmonicityTier, PointProcess, and global signal stats.
  if (options.pitch || options.harmonicity || options.voiceReport) {
    const g: MultiAnalysisOptions = {};
    if (options.pitch) g.pitch = options.pitch;
    if (options.harmonicity) g.harmonicity = options.harmonicity;
    if (options.voiceReport) g.voiceReport = options.voiceReport;
    groups.push(g);
  }

  // 2. Formant + CPPS group: share sinc_resample + pre-emphasis when target_fs matches,
  //    otherwise run formants and cpps in parallel on separate workers.
  if (options.formants && options.cpps) {
    if (canShareFormantCppsPreprocess(sampleRate, options.formants, options.cpps)) {
      groups.push({ formants: options.formants, cpps: options.cpps });
    } else {
      groups.push({ formants: options.formants });
      groups.push({ cpps: options.cpps });
    }
  } else if (options.formants) {
    groups.push({ formants: options.formants });
  } else if (options.cpps) {
    groups.push({ cpps: options.cpps });
  }

  // 3. Filterbank group: Mel + Bark share one STFT pass; MFCC reuses MelSpectrogram.
  if (options.melSpectrogram || options.barkSpectrogram || options.mfcc) {
    const g: MultiAnalysisOptions = {};
    if (options.melSpectrogram) g.melSpectrogram = options.melSpectrogram;
    if (options.barkSpectrogram) g.barkSpectrogram = options.barkSpectrogram;
    if (options.mfcc) g.mfcc = options.mfcc;
    groups.push(g);
  }

  // 4. Heavy standalone spectrogram group.
  if (options.spectrogram) {
    groups.push({ spectrogram: options.spectrogram });
  }

  // 5. Light/spectral group (intensity + LTAS/CoG).
  if (options.intensity || options.spectral) {
    const g: MultiAnalysisOptions = {};
    if (options.intensity) g.intensity = options.intensity;
    if (options.spectral) g.spectral = options.spectral;
    groups.push(g);
  }

  return groups;
}

/**
 * Multi-worker pool client communicating with off-main-thread `NganEngine`
 * instances running inside Web Workers (or Node.js `worker_threads`).
 *
 * Features:
 * - Single-compile `WebAssembly.Module` sharing across all workers in the pool
 * - Parallel execution of concurrent RPCs
 * - Dependency-aware parallel execution of `analyze` / `analyzeAll` that keeps
 *   intermediate-sharing analyses together on the same worker while running
 *   independent groups in parallel across cores
 * - Parallel overlap-save chunk execution for `analyzeLongAudio` and
 *   `streamLongAudio` with strict chunk ordering, monotonic progress, and
 *   `AbortSignal` cancellation.
 */
export class NganWorkerPool {
  private readonly slots: WorkerSlot[] = [];
  private readonly queue: QueuedTask[] = [];
  private nextId = 1;
  private terminated = false;

  private constructor(workers: WorkerLike[]) {
    for (let i = 0; i < workers.length; i++) {
      this.slots.push(this.attachWorker(i, workers[i]!));
    }
  }

  /** Total number of workers in the pool. */
  get poolSize(): number {
    return this.slots.length;
  }

  /** Number of workers currently executing a task. */
  get activeWorkers(): number {
    let count = 0;
    for (const s of this.slots) {
      if (s.busy && !s.dead) count++;
    }
    return count;
  }

  /** Number of tasks currently waiting in the queue for an idle worker. */
  get queuedTasks(): number {
    return this.queue.length;
  }

  private attachWorker(index: number, worker: WorkerLike): WorkerSlot {
    const slot: WorkerSlot = {
      index,
      worker,
      busy: false,
      dead: false,
      deathError: null,
      activeTask: null,
      detachListener: () => {},
    };

    const handleRaw = (raw: unknown) => {
      const msg = (
        raw && typeof raw === 'object' && 'data' in raw && !('type' in raw)
          ? (raw as { data: unknown }).data
          : raw
      ) as WorkerResponse | null;
      if (!msg || typeof msg !== 'object' || typeof msg.id !== 'number') {
        return;
      }
      const task = slot.activeTask;
      if (!task || task.id !== msg.id) return;

      if (msg.type === 'ready') {
        this.finishSlot(slot, task);
        if (!task.cancelled) task.resolve(undefined);
      } else if (msg.type === 'result') {
        this.finishSlot(slot, task);
        if (!task.cancelled) task.resolve(msg.result);
      } else if (msg.type === 'done') {
        this.finishSlot(slot, task);
        if (!task.cancelled) task.resolve(undefined);
      } else if (msg.type === 'error') {
        this.finishSlot(slot, task);
        if (!task.cancelled) task.reject(reconstructError(msg.error));
      }
    };

    const handleErr = (err: unknown) => {
      const error = err instanceof Error ? err : new Error(String(err));
      slot.dead = true;
      if (!slot.deathError) {
        slot.deathError = error;
      }
      slot.busy = false;
      const task = slot.activeTask;
      slot.activeTask = null;
      task?.detachAbort?.();
      if (task && !task.cancelled) {
        task.reject(error);
      }
      // If all workers died, reject remaining queued tasks.
      if (this.slots.every((s) => s.dead)) {
        while (this.queue.length > 0) {
          const q = this.queue.shift()!;
          q.detachAbort?.();
          if (!q.cancelled) q.reject(error);
        }
      } else {
        this.dispatchNext();
      }
    };

    const handleExit = (code: unknown) => {
      if (this.terminated || slot.dead) return;
      handleErr(
        new Error(
          `Ngan worker #${slot.index} exited unexpectedly with code ${String(code)}`,
        ),
      );
    };

    if (typeof worker.addEventListener === 'function') {
      const msgListener = (ev: MessageEvent) => handleRaw(ev.data);
      const errListener = (ev: ErrorEvent) => handleErr(ev.error ?? ev.message);
      worker.addEventListener('message', msgListener);
      worker.addEventListener('error', errListener);
      slot.detachListener = () => {
        worker.removeEventListener?.('message', msgListener);
        worker.removeEventListener?.('error', errListener);
      };
    } else if (typeof worker.on === 'function') {
      worker.on('message', handleRaw);
      worker.on('error', handleErr);
      worker.on('exit', handleExit);
      slot.detachListener = () => {
        worker.off?.('message', handleRaw);
        worker.off?.('error', handleErr);
        worker.off?.('exit', handleExit);
      };
    }

    return slot;
  }

  private finishSlot(slot: WorkerSlot, task: QueuedTask): void {
    slot.activeTask = null;
    slot.busy = false;
    task.detachAbort?.();
    this.dispatchNext();
  }

  private dispatchNext(): void {
    if (this.terminated) return;
    while (this.queue.length > 0) {
      const slot = this.slots.find((s) => !s.busy && !s.dead);
      if (!slot) return;
      const task = this.queue.shift()!;
      if (task.cancelled) {
        task.detachAbort?.();
        continue;
      }
      slot.busy = true;
      slot.activeTask = task;
      try {
        if (task.transfer && task.transfer.length > 0) {
          slot.worker.postMessage(task.message, task.transfer);
        } else {
          slot.worker.postMessage(task.message);
        }
      } catch (err) {
        slot.busy = false;
        slot.activeTask = null;
        task.detachAbort?.();
        if (!task.cancelled) {
          task.reject(err);
        }
      }
    }
  }

  private initSlot(
    slot: WorkerSlot,
    prepared: PreparedWasmInit,
    wasmSource?: WasmSource,
  ): Promise<void> {
    const send = (payload: WasmSource | ArrayBuffer, transfer: Transferable[]) => {
      if (slot.dead) {
        return Promise.reject(
          slot.deathError ?? new Error(`Ngan worker #${slot.index} failed before init.`),
        );
      }
      const id = this.nextId++;
      return new Promise<void>((resolve, reject) => {
        const task: QueuedTask = {
          id,
          message: { type: 'init', id, wasmSource: payload },
          transfer,
          resolve,
          reject,
          cancelled: false,
        };
        slot.busy = true;
        slot.activeTask = task;
        try {
          if (transfer.length > 0) {
            slot.worker.postMessage(task.message, transfer);
          } else {
            slot.worker.postMessage(task.message);
          }
        } catch (err) {
          slot.busy = false;
          slot.activeTask = null;
          reject(err);
        }
      });
    };

    return (async () => {
      try {
        const { payload, transfer } = makeWorkerInitPayload(prepared, false);
        await send(payload, transfer);
      } catch (err) {
        // Fallback if structured-cloning WebAssembly.Module is not supported
        // in the current runtime.
        if (prepared.compiledModule && !(wasmSource instanceof WebAssembly.Module)) {
          if (!prepared.rawBytes) {
            const buf = await resolveWasmBytes(wasmSource);
            prepared.rawBytes =
              buf instanceof ArrayBuffer
                ? new Uint8Array(buf)
                : new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
          }
          const { payload, transfer } = makeWorkerInitPayload(prepared, true);
          await send(payload, transfer);
          return;
        }
        throw err;
      }
    })();
  }

  /** @internal */
  static async connect(
    options: NganWorkerOptions = {},
  ): Promise<NganWorkerPool> {
    let workers: WorkerLike[];
    if (options.workers && options.workers.length > 0) {
      workers = [...options.workers];
    } else if (options.worker) {
      workers = [options.worker];
    } else {
      const targetSize = Math.max(
        1,
        Math.floor(options.poolSize ?? (await detectDefaultPoolSize())),
      );
      workers = await Promise.all(
        Array.from({ length: targetSize }, () =>
          spawnDefaultWorker(options.workerUrl),
        ),
      );
    }

    const pool = new NganWorkerPool(workers);
    try {
      const prepared = await prepareWasmInit(options.wasmSource);
      await Promise.all(
        pool.slots.map((slot) =>
          pool.initSlot(slot, prepared, options.wasmSource),
        ),
      );
      return pool;
    } catch (err) {
      await pool.terminate().catch(() => {});
      throw err;
    }
  }

  private enqueue<T>(
    messageBuilder: (id: number) => Record<string, unknown>,
    transfer?: Transferable[],
    signal?: AbortSignal,
  ): Promise<T> {
    if (this.terminated) {
      return Promise.reject(new Error('NganWorkerPool has been terminated.'));
    }
    if (this.slots.every((s) => s.dead)) {
      return Promise.reject(new Error('All workers in NganWorkerPool have failed.'));
    }
    if (signal?.aborted) {
      return Promise.reject(createAbortError());
    }

    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      const task: QueuedTask = {
        id,
        message: messageBuilder(id),
        transfer,
        resolve,
        reject,
        cancelled: false,
        signal,
      };

      if (signal) {
        const onAbort = () => {
          if (task.cancelled) return;
          task.cancelled = true;
          const qIdx = this.queue.indexOf(task);
          if (qIdx >= 0) {
            this.queue.splice(qIdx, 1);
          } else {
            const owner = this.slots.find((s) => s.activeTask === task);
            if (owner && !owner.dead) {
              try {
                owner.worker.postMessage({ type: 'cancel', id: task.id });
              } catch {
                // Ignore cancel errors on closing worker
              }
            }
          }
          task.detachAbort?.();
          reject(createAbortError());
        };
        signal.addEventListener('abort', onAbort, { once: true });
        task.detachAbort = () => {
          signal.removeEventListener('abort', onAbort);
        };
      }

      this.queue.push(task);
      this.dispatchNext();
    });
  }

  private call<T>(
    method: string,
    args: unknown[],
    transfer?: Transferable[],
  ): Promise<T> {
    return this.enqueue<T>(
      (id) => ({ type: 'call', id, method, args }),
      transfer,
    );
  }

  analyzeIntensity(
    samples: SampleArray,
    sampleRate: number,
    options: IntensityOptions = {},
  ): Promise<IntensityTier> {
    return this.call('analyzeIntensity', [samples, sampleRate, options]);
  }

  analyzePitch(
    samples: SampleArray,
    sampleRate: number,
    options: PitchOptions = {},
  ): Promise<PitchTier> {
    return this.call('analyzePitch', [samples, sampleRate, options]);
  }

  analyzeFormants(
    samples: SampleArray,
    sampleRate: number,
    options: FormantOptions = {},
  ): Promise<FormantTier> {
    return this.call('analyzeFormants', [samples, sampleRate, options]);
  }

  analyzeHarmonicity(
    samples: SampleArray,
    sampleRate: number,
    options: HarmonicityOptions = {},
  ): Promise<HarmonicityTier> {
    return this.call('analyzeHarmonicity', [samples, sampleRate, options]);
  }

  analyzeSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: SpectrogramOptions = {},
  ): Promise<Spectrogram> {
    return this.call('analyzeSpectrogram', [samples, sampleRate, options]);
  }

  analyzeVoiceReport(
    samples: SampleArray,
    sampleRate: number,
    options: VoiceReportOptions = {},
  ): Promise<VoiceReport> {
    return this.call('analyzeVoiceReport', [samples, sampleRate, options]);
  }

  analyzeSpectral(
    samples: SampleArray,
    sampleRate: number,
    options: SpectralOptions = {},
  ): Promise<SpectralAnalysis> {
    return this.call('analyzeSpectral', [samples, sampleRate, options]);
  }

  analyzeSpectrum(samples: SampleArray, sampleRate: number): Promise<Spectrum> {
    return this.call('analyzeSpectrum', [samples, sampleRate]);
  }

  analyzeCepstrum(samples: SampleArray, sampleRate: number): Promise<Cepstrum> {
    return this.call('analyzeCepstrum', [samples, sampleRate]);
  }

  analyzeLpc(samples: SampleArray, sampleRate: number, options: LpcOptions = {}): Promise<Lpc> {
    return this.call('analyzeLpc', [samples, sampleRate, options]);
  }

  analyzeFormantPath(samples: SampleArray, sampleRate: number, options: FormantPathOptions = {}): Promise<FormantPath> {
    return this.call('analyzeFormantPath', [samples, sampleRate, options]);
  }

  detectSilences(samples: SampleArray, sampleRate: number, options: SilenceOptions = {}): Promise<SilenceResult> {
    return this.call('detectSilences', [samples, sampleRate, options]);
  }

  analyzeTone(samples: SampleArray, sampleRate: number, options: ToneOptions = {}): Promise<ToneContour> {
    return this.call('analyzeTone', [samples, sampleRate, options]);
  }

  detectSpeechActivity(samples: SampleArray, sampleRate: number, options: SpeechActivityOptions = {}): Promise<SpeechActivityResult> {
    return this.call('detectSpeechActivity', [samples, sampleRate, options]);
  }

  changeGender(samples: SampleArray, sampleRate: number, options: ChangeGenderOptions = {}): Promise<Float64Array> {
    return this.call('changeGender', [samples, sampleRate, options]);
  }

  dtw(a: SampleArray, b: SampleArray, options: DtwOptions = {}): Promise<DtwResult> {
    return this.call('dtw', [a, b, options]);
  }

  /** Keep at most one recording per worker in flight, preserving corpus order. */
  async analyzeTextGridBatch(inputs: readonly TextGridInput[], options: TextGridAnalysisOptions = {}): Promise<TextGridBatchResult[]> {
    const results = new Array<TextGridBatchResult>(inputs.length);
    let next = 0;
    const run = async () => {
      while (next < inputs.length) {
        const i = next++;
        const input = inputs[i]!;
        const rows = await this.call<TextGridBatchResult[]>('analyzeTextGridBatch', [[input], options]);
        results[i] = rows[0]!;
      }
    };
    await Promise.all(Array.from({ length: Math.min(this.poolSize, inputs.length) }, run));
    return results;
  }

  analyzeTextGridSegments(
    samples: SampleArray,
    sampleRate: number,
    textGridSource: string,
    options: TextGridAnalysisOptions = {},
  ): Promise<SegmentSummary[]> {
    return this.call('analyzeTextGridSegments', [
      samples,
      sampleRate,
      textGridSource,
      options,
    ]);
  }

  analyzeCpps(
    samples: SampleArray,
    sampleRate: number,
    options: CppsOptions = {},
  ): Promise<CppsAnalysis> {
    return this.call('analyzeCpps', [samples, sampleRate, options]);
  }

  analyzeMfcc(
    samples: SampleArray,
    sampleRate: number,
    options: MfccOptions = {},
  ): Promise<MfccResult> {
    return this.call('analyzeMfcc', [samples, sampleRate, options]);
  }

  analyzeMelSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): Promise<FilterBankMatrix> {
    return this.call('analyzeMelSpectrogram', [samples, sampleRate, options]);
  }

  analyzeBarkSpectrogram(
    samples: SampleArray,
    sampleRate: number,
    options: FilterBankSpectrogramOptions = {},
  ): Promise<FilterBankMatrix> {
    return this.call('analyzeBarkSpectrogram', [samples, sampleRate, options]);
  }

  manipulatePsola(
    samples: SampleArray,
    sampleRate: number,
    options: PsolaOptions = {},
  ): Promise<Float64Array> {
    return this.call('manipulatePsola', [samples, sampleRate, options]);
  }

  /**
   * Run any selected subset of acoustic analyses on `samples`, automatically
   * co-locating intermediate-sharing analyses (`pitch + harmonicity + voiceReport`,
   * `formants + cpps` with matching resampling cutoff, `mel + bark + mfcc`) on
   * the same worker while executing independent groups in parallel across the
   * Worker Pool.
   */
  async analyze(
    samples: SampleArray,
    sampleRate: number,
    options: MultiAnalysisOptions = {},
  ): Promise<MultiAnalysisResult> {
    const groups = partitionAnalysisGroups(sampleRate, options);
    if (groups.length === 0) {
      return {
        sampleRate,
        duration: sampleRate > 0 ? samples.length / sampleRate : 0,
      };
    }
    if (
      this.poolSize <= 1 ||
      groups.length === 1 ||
      samples.length < 2048
    ) {
      return this.call<MultiAnalysisResult>('analyze', [
        samples,
        sampleRate,
        options,
      ]);
    }
    const partials = await Promise.all(
      groups.map((group) =>
        this.call<MultiAnalysisResult>('analyze', [samples, sampleRate, group]),
      ),
    );
    const merged: MultiAnalysisResult = {
      sampleRate,
      duration: sampleRate > 0 ? samples.length / sampleRate : 0,
    };
    for (const part of partials) {
      if (part.intensity !== undefined) merged.intensity = part.intensity;
      if (part.pitch !== undefined) merged.pitch = part.pitch;
      if (part.formants !== undefined) merged.formants = part.formants;
      if (part.harmonicity !== undefined) merged.harmonicity = part.harmonicity;
      if (part.spectrogram !== undefined) merged.spectrogram = part.spectrogram;
      if (part.voiceReport !== undefined) merged.voiceReport = part.voiceReport;
      if (part.cpps !== undefined) merged.cpps = part.cpps;
      if (part.melSpectrogram !== undefined)
        merged.melSpectrogram = part.melSpectrogram;
      if (part.barkSpectrogram !== undefined)
        merged.barkSpectrogram = part.barkSpectrogram;
      if (part.mfcc !== undefined) merged.mfcc = part.mfcc;
      if (part.spectral !== undefined) merged.spectral = part.spectral;
    }
    return merged;
  }

  /**
   * Run intensity, pitch, formants (plus any optional extras) across the Worker
   * Pool with dependency-aware intermediate reuse.
   */
  async analyzeAll(
    samples: SampleArray,
    sampleRate: number,
    options: AnalyzeAllOptions = {},
  ): Promise<AcousticAnalysis> {
    const res = await this.analyze(samples, sampleRate, {
      ...options,
      intensity: options.intensity ?? true,
      pitch: options.pitch ?? true,
      formants: options.formants ?? true,
    });
    return res as AcousticAnalysis;
  }

  private async prepareRates(samples: SampleArray, sampleRate: number,
    options: LongAudioAnalysisOptions, chunks: number): Promise<PreparedRate[]> {
    const rates = chunkRates(samples.length, sampleRate, options, chunks);
    if (!rates.length) return [];
    return this.enqueue<PreparedRate[]>(id => ({
      type: 'call', id, method: 'prepareChunkRates', args: [samples, sampleRate, rates],
    }), [], options.signal);
  }

  private runChunk(
    samples: SampleArray,
    sampleRate: number,
    descriptor: AudioChunkDescriptor,
    rates: PreparedRate[],
    serializableOpts: Omit<
      LongAudioAnalysisOptions,
      'onProgress' | 'onChunk' | 'signal' | 'transfer'
    >,
    signal?: AbortSignal,
  ): Promise<AudioChunkAnalysisResult> {
    const { slice, transfer } = copyChunkSlice(
      samples,
      descriptor.sliceStartSample,
      descriptor.sliceEndSample,
    );
    const prepared = sliceRates(rates, descriptor);
    for (const input of prepared) transfer.push(input.samples.buffer as ArrayBuffer);
    return this.enqueue<AudioChunkAnalysisResult>(
      (id) => ({
        type: 'analyzeChunk',
        id,
        samples: slice,
        sampleRate,
        descriptor,
        prepared,
        options: serializableOpts,
      }),
      transfer,
      signal,
    );
  }

  /**
   * Run overlap-save chunked analysis in parallel across the Worker Pool with
   * live `onProgress`, `onChunk`, and `AbortSignal` support. Within every chunk,
   * each worker reuses cached WASM intermediates across all enabled analyses.
   */
  async analyzeLongAudio(
    samples: SampleArray,
    sampleRate: number,
    options: LongAudioAnalysisOptions = {},
  ): Promise<LongAudioAnalysisResult> {
    if (this.terminated) {
      throw new Error('NganWorkerPool has been terminated.');
    }
    if (options.signal?.aborted) {
      throw createAbortError();
    }

    if (options.retainChunks === false && options.mergeResults !== false) {
      // Bound out-of-order replies using the same backpressure as streaming.
      return mergeChunkStream(
        this.streamLongAudio(samples, sampleRate, options),
        sampleRate,
        sampleRate > 0 ? samples.length / sampleRate : 0,
      );
    }

    const {
      onProgress,
      onChunk,
      signal,
      transfer: _transfer,
      ...serializableOpts
    } = options;

    const totalSamples = samples.length;
    const totalDurationSeconds = sampleRate > 0 ? totalSamples / sampleRate : 0;
    const descriptors = planAudioChunks(totalSamples, sampleRate, options);
    if (descriptors.length === 0) {
      return {
        sampleRate,
        duration: totalDurationSeconds,
        totalChunks: 0,
        chunks: [],
      };
    }

    const tStart = performance.now();
    const rates = await this.prepareRates(samples, sampleRate, options, descriptors.length);
    if (signal?.aborted) throw createAbortError();
    const results = new Array<AudioChunkAnalysisResult>(descriptors.length);
    const localAbort = new AbortController();
    const onExternalAbort = () => localAbort.abort();
    signal?.addEventListener('abort', onExternalAbort, { once: true });

    let nextIdx = 0;
    let completedSamples = 0;
    let firstError: unknown = null;

    const workerLoop = async () => {
      while (true) {
        if (firstError !== null || localAbort.signal.aborted) return;
        const idx = nextIdx++;
        if (idx >= descriptors.length) return;
        const desc = descriptors[idx]!;
        try {
          const chunkResult = await this.runChunk(
            samples,
            sampleRate,
            desc,
            rates,
            serializableOpts,
            localAbort.signal,
          );
          if (localAbort.signal.aborted) return;
          results[desc.chunkIndex] = chunkResult;
          completedSamples += desc.coreEndSample - desc.coreStartSample;
          const processedSamples = Math.min(totalSamples, completedSamples);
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
          onProgress?.(progress);
          onChunk?.(chunkResult, progress);
        } catch (err) {
          if (firstError === null) {
            firstError = err;
            localAbort.abort();
          }
          return;
        }
      }
    };

    try {
      const concurrency = Math.min(this.poolSize, descriptors.length);
      await Promise.all(Array.from({ length: concurrency }, () => workerLoop()));
      if (firstError !== null) {
        throw firstError;
      }
      if (signal?.aborted) {
        throw createAbortError();
      }
      if (options.mergeResults === false) {
        return {
          sampleRate,
          duration: totalDurationSeconds,
          totalChunks: results.length,
          chunks: results,
        };
      }
      return mergeChunkAnalyses(results, sampleRate, totalDurationSeconds);
    } finally {
      signal?.removeEventListener('abort', onExternalAbort);
    }
  }

  /**
   * Stream overlap-save chunked analyses in parallel across the Worker Pool,
   * yielding chunks in strict ascending `chunkIndex` order with bounded
   * in-flight backpressure.
   */
  async *streamLongAudio(
    samples: SampleArray,
    sampleRate: number,
    options: LongAudioAnalysisOptions = {},
  ): AsyncGenerator<AudioChunkAnalysisResult, void, unknown> {
    if (this.terminated) {
      throw new Error('NganWorkerPool has been terminated.');
    }
    if (options.signal?.aborted) {
      throw createAbortError();
    }

    const {
      onProgress,
      onChunk,
      signal,
      transfer: _transfer,
      ...serializableOpts
    } = options;

    const totalSamples = samples.length;
    const totalDurationSeconds = sampleRate > 0 ? totalSamples / sampleRate : 0;
    const descriptors = planAudioChunks(totalSamples, sampleRate, options);
    if (descriptors.length === 0) return;

    const tStart = performance.now();
    const rates = await this.prepareRates(samples, sampleRate, options, descriptors.length);
    if (signal?.aborted) throw createAbortError();
    const localAbort = new AbortController();
    const onExternalAbort = () => localAbort.abort();
    signal?.addEventListener('abort', onExternalAbort, { once: true });

    const ready = new Map<number, AudioChunkAnalysisResult>();
    const maxInFlight = Math.max(1, this.poolSize);
    let nextDispatch = 0;
    let nextYield = 0;
    let inFlight = 0;
    let failure: unknown = null;
    let wakeResolver: (() => void) | null = null;

    const wake = () => {
      const fn = wakeResolver;
      wakeResolver = null;
      fn?.();
    };

    const scheduleMore = () => {
      while (
        !localAbort.signal.aborted &&
        failure === null &&
        nextDispatch < descriptors.length &&
        inFlight < maxInFlight &&
        nextDispatch - nextYield < maxInFlight * 2
      ) {
        const desc = descriptors[nextDispatch++]!;
        inFlight++;
        void this.runChunk(
          samples,
          sampleRate,
          desc,
          rates,
          serializableOpts,
          localAbort.signal,
        ).then(
          (chunkResult) => {
            inFlight--;
            ready.set(desc.chunkIndex, chunkResult);
            wake();
          },
          (err) => {
            inFlight--;
            if (failure === null) {
              failure = err;
              localAbort.abort();
            }
            wake();
          },
        );
      }
    };

    scheduleMore();

    try {
      while (nextYield < descriptors.length) {
        if (failure !== null) {
          throw failure;
        }
        if (signal?.aborted) {
          throw createAbortError();
        }
        const chunkResult = ready.get(nextYield);
        if (chunkResult) {
          ready.delete(nextYield);
          const desc = descriptors[nextYield]!;
          nextYield++;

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
          onProgress?.(progress);
          onChunk?.(chunkResult, progress);

          scheduleMore();
          yield chunkResult;
          continue;
        }
        await new Promise<void>((resolve) => {
          wakeResolver = resolve;
        });
      }
    } finally {
      localAbort.abort();
      signal?.removeEventListener('abort', onExternalAbort);
    }
  }

  /** Terminate all underlying workers in the pool and reject any pending calls. */
  async terminate(): Promise<void> {
    if (this.terminated) return;
    this.terminated = true;

    const termErr = new Error('NganWorkerPool terminated.');
    while (this.queue.length > 0) {
      const task = this.queue.shift()!;
      task.detachAbort?.();
      if (!task.cancelled) task.reject(termErr);
    }

    await Promise.all(
      this.slots.map(async (slot) => {
        slot.detachListener();
        const active = slot.activeTask;
        slot.activeTask = null;
        slot.busy = false;
        slot.dead = true;
        active?.detachAbort?.();
        if (active && !active.cancelled) {
          active.reject(termErr);
        }
        await slot.worker.terminate?.();
      }),
    );
  }
}

/** Backward-compatible alias for `NganWorkerPool`. */
export { NganWorkerPool as NganWorkerClient };

/**
 * Spawn an off-main-thread pool of Web Workers (or Node `worker_threads`
 * workers) running `@wrinh/ngan` and resolve a ready-to-use `NganWorkerPool`.
 */
export function createNganWorkerPool(
  options: NganWorkerOptions = {},
): Promise<NganWorkerPool> {
  return NganWorkerPool.connect(options);
}

/**
 * Spawn an off-main-thread Worker Pool running `@wrinh/ngan` (defaults to up to
 * 4 workers matching `hardwareConcurrency`, or 1 worker when a custom `worker`
 * is passed).
 */
export function createNganWorker(
  options: NganWorkerOptions = {},
): Promise<NganWorkerPool> {
  return NganWorkerPool.connect(options);
}
