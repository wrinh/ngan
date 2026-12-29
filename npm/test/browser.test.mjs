// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';

// Respect the Playwright environment and support a repository-local
// browser install. The library resolves its cache at import time.
const localCache = fileURLToPath(new URL('../../_build/pw/', import.meta.url));
if (!process.env.PLAYWRIGHT_BROWSERS_PATH && existsSync(localCache)) {
  process.env.PLAYWRIGHT_BROWSERS_PATH = localCache;
}
const { chromium, firefox, webkit } = await import('playwright');
const browsers = { chromium, firefox, webkit };
const baseline = process.env.NGAN_BROWSER_BASELINE;
const names = process.env.NGAN_BROWSER ? [process.env.NGAN_BROWSER] : Object.keys(browsers);

// The browser loads the actual published ESM, Worker entry point, WASM
// and worklet over localhost. Serve only build outputs and test fixtures.
const server = createServer(async (req, res) => {
  if (req.url === '/') {
    res.setHeader('Content-Type', 'text/html');
    res.end('<!doctype html><title>ngan SDK</title>');
    return;
  }
  const oldFile = baseline && /^\/baseline\/([\w-]+\.(?:js|wasm))$/.exec(req.url);
  if (oldFile || /^\/(dist\/[\w-]+\.(js|wasm)|test\/fixtures\/[\w-]+\.(json|s16le))$/.test(req.url)) {
    try {
      const data = await readFile(oldFile ? join(baseline, oldFile[1]) : new URL('..' + req.url, import.meta.url));
      res.setHeader('Content-Type', req.url.endsWith('.js') ? 'text/javascript' :
        req.url.endsWith('.wasm') ? 'application/wasm' : 'application/octet-stream');
      res.end(data);
      return;
    } catch {}
  }
  res.writeHead(404).end();
});
test.before(() => new Promise((resolve, reject) =>
  server.once('error', reject).listen(0, '127.0.0.1', resolve)));
test.after(() => server.close());

for (const name of names) {
  test(name + ' browser SDK', { timeout: 90000 }, async t => {
    assert.ok(Object.hasOwn(browsers, name), 'Set NGAN_BROWSER to chromium, firefox or webkit');
    const browser = await browsers[name].launch({ headless: true });
    t.after(() => browser.close());
    t.diagnostic(name + ' ' + browser.version());
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', err => errors.push(err.message));
    await page.goto('http://127.0.0.1:' + server.address().port);
    await page.evaluate(async () => {
      window.sdk = await import('/dist/index.js');
      window.ngan = await sdk.createNgan();
      const pcm = await (await fetch('/test/fixtures/glide.s16le')).arrayBuffer();
      window.signal = Float64Array.from(new Int16Array(pcm), v => v / 32768);
      window.gold = (await (await fetch('/test/fixtures/praat7.json')).json()).sounds[0];
    });

    await t.test('Praat 7 measurements from WasmGC', async () => {
      const diff = await page.evaluate(() => {
        const analysis = ngan.analyze(signal, 16000, {
          formants: true, mfcc: true, voiceReport: true,
          cpps: { fitMethod: 'least_squares', lineType: 'straight', subtractTiltBeforeSmoothing: false,
            timeAveragingWindow: 0.01, quefrencyAveragingWindow: 0.001 },
        });
        return [
          Math.max(...gold.formants.flatMap((row, i) => {
            const peaks = analysis.formants.frames[i].formants;
            if (2*peaks.length + 1 !== row.length) throw new Error('Burg peak count in frame ' + i);
            return peaks.flatMap((f, j) => [Math.abs(f.frequency - row[2*j+1]),
              Math.abs(f.bandwidth - row[2*j+2])]);
          })),
          Math.max(...analysis.mfcc.frames.flatMap((f, i) =>
            [f.c0, ...f.coeffs].map((v, j) => Math.abs(v - gold.mfcc[i][j])))),
          Math.abs(analysis.voiceReport.shimmer.localRel - gold.shimmer[0]),
          Math.abs(analysis.cpps.cppsDb - gold.leastSquares),
        ];
      });
      for (const [i, limit] of [0.05, 1e-6, 1e-8, 1e-4].entries())
        assert.ok(diff[i] <= limit, 'measurement errors ' + diff.join(', '));
    });

    await t.test('extended features and ordered TextGrid jobs in real workers', async () => {
      const result = await page.evaluate(async () => {
        const pool = await sdk.createNganWorkerPool({ poolSize: 2 });
        try {
          const fs = 16000;
          const vad = await pool.detectSilences(signal, fs);
          const activity = await pool.detectSpeechActivity(signal, fs);
          if (activity.tiers.length !== 3 || activity.intervals.at(-1).xmax !== signal.length / fs) {
            throw new Error('Incomplete speech activity TextGrid');
          }
          let s = 1234;
          const modNoise = Float64Array.from({ length: fs }, (_, i) => {
            s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
            const env = 0.1 + 0.9 * (0.5 + 0.5 * Math.sin((2 * Math.PI * 2 * i) / fs));
            return 0.05 * env * (s / 2147483648 - 1);
          });
          const adaptiveNoise = await pool.detectSpeechActivity(modNoise, fs, { mode: 'adaptive' });
          if (adaptiveNoise.intervals.length !== 1 || adaptiveNoise.intervals[0].text !== 'non-speech') {
            throw new Error('Adaptive VAD flagged modulated noise');
          }
          const voiceAlt = await pool.changeGender(signal, fs, {
            durationFactor: 1.25, pitchMedian: 200, seed: 42,
          });
          const item = { samples: signal, sampleRate: fs, textGrid: vad.textGrid };
          const [rows, path, tone, lpc, spectrum, cepstrum, voice, alignment] = await Promise.all([
            pool.analyzeTextGridBatch([{ ...item, id: 'a' }, { ...item, id: 'b', textGrid: 'bad' },
              { ...item, id: 'c' }], { trajectoryPoints: [0.25, 0.75] }),
            pool.analyzeFormantPath(signal, fs, { steps: 1 }),
            pool.analyzeTone(signal, fs, { count: 3 }),
            pool.analyzeLpc(signal, fs),
            pool.analyzeSpectrum(signal, fs),
            pool.analyzeCepstrum(signal, fs),
            pool.changeGender(signal, fs, { durationFactor: 1.25, pitchMedian: 200 }),
            pool.dtw([1, 2, 3], [1, 1, 2, 3], { radius: 1 }),
          ]);
          if (voiceAlt.length !== voice.length || voiceAlt.every((v, i) => v === voice[i])) {
            throw new Error('Change gender seed did not vary unvoiced hops');
          }
          return [rows.map(r => [r.id, r.segments?.[0].trajectory.length ?? !!r.error]),
            path.candidates.length, path.selected.frames.length, path.path instanceof Int32Array,
            typeof tone.reference, tone.points.map(p => p.level), lpc.frames[0].coefficients.length,
            spectrum.real.length, cepstrum.values.length, voice.length, alignment.cost];
        } finally {
          await pool.terminate();
        }
      });
      assert.deepEqual(result, [[['a', 2], ['b', true], ['c', 2]], 3, 93, true,
        'number', [1, null, 5], 16, 4097, 4097, 10240, 0]);
    });

    await t.test('FormantPath, silence detection, LTSF and Change gender timings', async t => {
      const data = await page.evaluate(async compare => {
        const ref = await (await fetch('/test/fixtures/praat7-features.json')).json();
        const old = compare ? await (await import('/baseline/index.js')).createNgan() : null;
        const fs = 16000;
        const padded = new Float64Array(fs);
        padded.set(signal, 4000);
        const path = ngan.analyzeFormantPath(signal, fs);
        const diff = Math.max(...ref.selected.map((hz, i) =>
          Math.abs(path.selected.frames[i].formants[0].frequency - hz)));
        const vad = ngan.detectSpeechActivity(padded, fs);
        const timings = [];
        // Batch fast calls for coarse browser clocks. Alternate builds to
        // reduce warmup and scheduling bias. Each call uploads its input.
        for (const [method, input, repeats, options] of [
          ['analyzeFormantPath', signal, 1, {}],
          ['detectSilences', padded, 8, {}],
          ['detectSpeechActivity', padded, 4, {}],
          ['changeGender', signal, 4, { pitchMedian: 200, pitchRangeFactor: 0, durationFactor: 1.25 }],
        ]) {
          const runs = [{ engine: ngan, times: [] }];
          if (old && old[method]) runs.push({ engine: old, times: [] });
          for (let i = -3; i < 11; i++) {
            for (const run of runs) {
              const start = performance.now();
              let result;
              for (let k = 0; k < repeats; k++) result = run.engine[method](input, fs, options);
              const elapsed = (performance.now() - start) / repeats;
              if (i >= 0) run.times.push(elapsed);
              if ((result.path?.length ?? result.intervals?.length ?? result.length) < 1) {
                throw new Error('Empty ' + method);
              }
            }
            runs.reverse();
          }
          for (const { engine, times } of runs) {
            times.sort((a, b) => a - b);
            timings.push({ method, build: engine === ngan ? 'current' : 'baseline',
              median: times[5], p90: times[9], seconds: input.length / fs });
          }
        }
        return { timings, diff, boundary: vad.intervals[1].xmin, stress: path.stress[4][8] };
      }, Boolean(baseline));
      assert.ok(data.diff < 0.05, 'selected F1 error ' + data.diff);
      assert.ok(Math.abs(data.boundary - 0.21) < 1e-9);
      assert.ok(Math.abs(data.stress - 61.819285929673576) < 1e-4);
      for (const { method, build, median, p90, seconds } of data.timings) {
        assert.ok(Number.isFinite(p90) && p90 >= median && median > 0);
        t.diagnostic(`${build} ${method} (${seconds}s) median ${median.toFixed(3)} ms, p90 ${p90.toFixed(3)} ms, ${(1000 * seconds / median).toFixed(1)}x real time`);
      }
    });

    // The Windows port of Playwright WebKit ships without Web Audio.
    // All CI engines must supply it. Never silently skip a missing API
    // elsewhere or substitute a mocked AudioContext.
    const noAudio = name === 'webkit' && process.platform === 'win32' &&
      await page.evaluate(() => !globalThis.AudioContext && !globalThis.OfflineAudioContext);
    const audio = { skip: noAudio && 'Windows WebKit build lacks Web Audio' };
    await t.test('decode a real PCM WAV through Web Audio', audio, async () => {
      const result = await page.evaluate(async () => {
        const wav = new ArrayBuffer(44 + 2*signal.length);
        const v = new DataView(wav);
        for (const [off, str] of [[0, 'RIFF'], [8, 'WAVEfmt '], [36, 'data']])
          for (let i=0; i<str.length; i++) v.setUint8(off+i, str.charCodeAt(i));
        for (const [off, value] of [[4,wav.byteLength-8],[16,16],[24,16000],[28,32000],[40,wav.byteLength-44]])
          v.setUint32(off,value,true);
        for (const [off, value] of [[20,1],[22,1],[32,2],[34,16]]) v.setUint16(off,value,true);
        signal.forEach((x,i) => v.setInt16(44+2*i,x*32768,true));
        const { samples, sampleRate } = await sdk.decodeAudio(wav, { targetSampleRate: 16000 });
        return [sampleRate, samples.length, ngan.analyzePitch(samples, sampleRate).frames[3].frequency];
      });
      assert.equal(result[0], 16000);
      assert.ok(Math.abs(result[1] - 8192) <= 2);
      assert.ok(result[2] > 160 && result[2] < 190);
    });

    await t.test('Worker Pool, streaming, cancellation and voice aggregation', async () => {
      const result = await page.evaluate(async () => {
        const pool = await sdk.createNganWorkerPool({ poolSize: 2 });
        try {
          const opts = { chunkDurationSeconds: 0.17, pitch: false, intensity: false, formants: false,
            voiceReport: true, spectrogram: { maxTimeColumns: 9 }, retainChunks: false };
          const full = ngan.analyzeVoiceReport(signal, 16000);
          const merged = await pool.analyzeLongAudio(signal, 16000, opts);
          const ids = [];
          for await (const part of pool.streamLongAudio(signal, 16000, opts)) ids.push(part.chunkIndex);
          const ac = new AbortController();
          ac.abort();
          let aborted = false;
          try { await pool.analyzeLongAudio(signal, 16000, { ...opts, signal: ac.signal }); }
          catch (e) { aborted = e.name === 'AbortError'; }
          return [ids, aborted, merged.chunks.length, merged.spectrogram.numberOfTimeFrames,
            Math.abs(full.meanPitchHz - merged.voiceReport.meanPitchHz)];
        } finally { await pool.terminate(); }
      });
      assert.deepEqual(result[0], [0,1,2,3]);
      assert.equal(result[1], true);
      assert.equal(result[2], 0);
      assert.ok(result[3] > 0 && result[3] <= 9);
      assert.ok(result[4] < 1e-8);
    });

    await t.test('isolated stream histories after ring-buffer wrap and reset', async () => {
      const result = await page.evaluate(() => {
        const opts = { sampleRate: 16000, hopDurationSeconds: 0.02,
          windowDurationSeconds: 0.08, historyDurationSeconds: 0.2 };
        const a = ngan.createStreamSession(opts);
        const b = ngan.createStreamSession(opts);
        for (let i = 0; i < signal.length; i += 128) {
          a.pushSamples(signal.subarray(i, i + 128));
          b.pushSamples(new Float64Array(128));
        }
        const silent = b.getRecentSamples(0.1).every(x => x === 0);
        b.reset();
        const recent = a.getRecentSamples(0.1);
        return [silent, b.totalSamples, a.totalSamples, recent.length,
          recent.every((x, i) => x === signal[signal.length - recent.length + i])];
      });
      assert.deepEqual(result, [true, 0, 8192, 1600, true]);
    });

    await t.test('shared resampling and CPPS frame counts in two real workers', async () => {
      const result = await page.evaluate(async () => {
        const pool = await sdk.createNganWorkerPool({ poolSize: 2 });
        try {
          const opts = { chunkDurationSeconds: 0.159, overlapDurationSeconds: 0,
            intensity: false, pitch: false, formants: true, mfcc: true,
            cpps: { fitMethod: 'least_squares', includeCepstrogram: true, maxTimeColumns: 11 } };
          const full = ngan.analyze(signal, 16000, opts);
          const merged = await pool.analyzeLongAudio(signal, 16000, opts);
          const raw = ngan.analyzeCpps(signal, 16000, { ...opts.cpps, maxTimeColumns: 0 });
          const grid = merged.cpps.cepstrogram;
          return [
            merged.chunks.reduce((n, c) => n + c.cppCount, 0) === raw.cepstrogram.numberOfTimeFrames,
            Math.abs(merged.cpps.cppsDb - full.cpps.cppsDb) < 1e-8,
            grid.numberOfTimeFrames === full.cpps.cepstrogram.numberOfTimeFrames &&
              grid.power.every((v, i) => Math.abs(v - full.cpps.cepstrogram.power[i]) < 1e-8*Math.max(1, v)),
            merged.formants.frames.length === full.formants.frames.length &&
              merged.formants.frames.every((f, i) =>
                f.formants.every((v, j) => v.frequency === full.formants.frames[i].formants[j].frequency)),
            merged.mfcc.frames.length === full.mfcc.frames.length &&
              merged.mfcc.frames.every((f, i) => f.c0 === full.mfcc.frames[i].c0),
            signal.length === 8192,
          ];
        } finally { await pool.terminate(); }
      });
      assert.deepEqual(result, [true, true, true, true, true, true]);
    });

    await t.test('combined analysis timing and reproducible default CPPS', async t => {
      // Diagnostic only. CI scheduling and timer resolution vary by engine.
      const { times, values } = await page.evaluate(() => {
        const times = [], values = [];
        const opts = { pitch: false, intensity: false, formants: true,
          voiceReport: true, mfcc: true, cpps: true };
        for (let i = 0; i < 6; i++) {
          const start = performance.now();
          const result = ngan.analyze(signal, 16000, opts);
          if (i) times.push(performance.now() - start);
          values.push(result.cpps.cppsDb);
        }
        return { times, values };
      });
      assert.ok(values.every(v => Number.isFinite(v) && v === values[0]));
      t.diagnostic('512 ms glide, median of five warm runs ' +
        times.sort((a, b) => a - b)[2].toFixed(2) + ' ms');
    });

    await t.test('48 kHz AudioWorklet to a 16 kHz streaming session', audio, async () => {
      const pitch = await page.evaluate(async () => {
        const ctx = new OfflineAudioContext(1, 24000, 48000);
        const url = sdk.createWorkletModuleUrl();
        try { await ctx.audioWorklet.addModule(url); } finally { URL.revokeObjectURL(url); }
        const processor = new AudioWorkletNode(ctx, sdk.NGAN_WORKLET_PROCESSOR_NAME,
          { processorOptions: { targetSampleRate: 16000, hopSamples: 320 } });
        const source = ctx.createOscillator();
        source.frequency.value = 220;
        source.connect(processor).connect(ctx.destination);
        const session = ngan.createStreamSession({ sampleRate: 16000, hopDurationSeconds: 0.02,
          windowDurationSeconds: 0.08, historyDurationSeconds: 0.2 });
        const done = new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('No worklet frames')), 10000);
          processor.onprocessorerror = () => reject(new Error('Worklet process error'));
          let count = 0;
          processor.port.onmessage = ({ data }) => {
            if (data.type !== 'samples') return;
            const frames = session.pushSamples(data.samples);
            if (++count >= 16 && frames.length) {
              clearTimeout(timer);
              resolve(frames.at(-1).pitch.frequency);
            }
          };
        });
        source.start();
        const [, frequency] = await Promise.all([ctx.startRendering(), done]);
        processor.port.close();
        return frequency;
      });
      assert.ok(Math.abs(pitch - 220) < 1, 'tracked pitch ' + pitch);
    });
    assert.deepEqual(errors, []);
  });
}
