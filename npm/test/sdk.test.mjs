// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import ts from 'typescript';

import {
  createNgan,
  NganEngine,
  Float64RingBuffer,
  resampleSinc,
  getWorkletProcessorSource,
  NGAN_WORKLET_PROCESSOR_NAME,
  hzToSemitones,
  semitonesToHz,
  hzToErb,
  erbToHz,
  hzToMel,
  melToHz,
  hzToBark,
  barkToHz,
  spectrogramToDbMatrix,
  planAudioChunks,
  mergeChunkAnalyses,
  createNganWorker,
  createNganWorkerPool,
  NganWorkerPool,
  NganWorkerClient,
} from '../dist/index.js';

function makeSine(freq, fs, duration) {
  const n = Math.floor(fs * duration);
  const out = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    out[i] = Math.sin((2 * Math.PI * freq * i) / fs);
  }
  return out;
}

function makeVowel(f0Start, f0End, fs, duration) {
  const n = Math.floor(fs * duration);
  const section = (freq, bw) => {
    const r = Math.exp((-Math.PI * bw) / fs);
    const theta = (2 * Math.PI * freq) / fs;
    return [-2 * r * Math.cos(theta), r * r];
  };
  const [s1a, s2] = section(500, 120);
  const [s1b] = section(1500, 120);
  const p1 = s1a + s1b;
  const p2 = s1a * s1b + 2 * s2;
  const p3 = (s1a + s1b) * s2;
  const p4 = s2 * s2;
  const x = new Float64Array(n);
  let phase = 0;
  let sincePulse = 0;
  for (let i = 0; i < n; i++) {
    const f0 = f0Start + (f0End - f0Start) * (i / n);
    phase += (2 * Math.PI * f0) / fs;
    if (phase >= 2 * Math.PI) {
      phase -= 2 * Math.PI;
      sincePulse = 0;
    } else {
      sincePulse++;
    }
    const pulse = Math.exp(-sincePulse * 0.15);
    const rnd = Math.sin((i + 1) * 12.9898) * 43758.5453;
    const noise = (rnd - Math.floor(rnd)) * 2 - 1;
    const e = pulse * 0.8 + noise * 0.01;
    x[i] =
      e -
      (i >= 1 ? p1 * x[i - 1] : 0) -
      (i >= 2 ? p2 * x[i - 2] : 0) -
      (i >= 3 ? p3 * x[i - 3] : 0) -
      (i >= 4 ? p4 * x[i - 4] : 0);
  }
  for (let i = n - 1; i >= 1; i--) {
    x[i] -= x[i - 1];
  }
  return x;
}

function makeNoiseVowel(f1, f2, bw, fs, duration) {
  const n = Math.floor(fs * duration);
  const r = Math.exp((-Math.PI * bw) / fs);
  const th1 = (2 * Math.PI * f1) / fs;
  const th2 = (2 * Math.PI * f2) / fs;
  const s1a = -2 * r * Math.cos(th1);
  const s1b = -2 * r * Math.cos(th2);
  const p1 = s1a + s1b;
  const p2 = s1a * s1b + 2 * r * r;
  const p3 = (s1a + s1b) * r * r;
  const p4 = r * r * r * r;
  const x = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    const s = Math.sin((i + 1) * 12.9898) * 43758.5453;
    const rnd = (s - Math.floor(s)) * 2 - 1;
    x[i] =
      rnd * 0.4 -
      (i >= 1 ? p1 * x[i - 1] : 0) -
      (i >= 2 ? p2 * x[i - 2] : 0) -
      (i >= 3 ? p3 * x[i - 3] : 0) -
      (i >= 4 ? p4 * x[i - 4] : 0);
  }
  return x;
}

const enginePromise = createNgan();

test('WASM exports match the published SDK names, kinds and parameter counts', async () => {
  const { exports } = await enginePromise;
  const declarations = readFileSync(new URL('../dist/types.d.ts', import.meta.url), 'utf8');
  const source = ts.createSourceFile('types.d.ts', declarations, ts.ScriptTarget.Latest);
  const api = source.statements.find(node =>
    ts.isInterfaceDeclaration(node) && node.name.text === 'NganWasmExports');
  assert.ok(api);
  assert.deepEqual(Object.keys(exports).sort(), api.members.map(m => m.name.text).sort());
  assert.ok(exports.memory instanceof WebAssembly.Memory);
  for (const member of api.members) {
    if (!ts.isMethodSignature(member)) continue;
    const name = member.name.text;
    assert.equal(typeof exports[name], 'function', name);
    assert.equal(exports[name].length, member.parameters.length, name);
  }
});

test('analyzeIntensity matches Praat 220 Hz sine SPL', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const samples = makeSine(220, fs, 1.0);
  const tier = engine.analyzeIntensity(samples, fs, { minPitch: 100 });
  assert.ok(tier.values.length > 50);
  const mid = tier.values[Math.floor(tier.values.length / 2)];
  assert.ok(Math.abs(mid - 90.9691) < 0.05, `expected ~90.9691, got ${mid}`);
});

test('analyzePitch (ac and cc) recovers 220 Hz and rejects silence', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const samples = makeSine(220, fs, 1.0);

  const ac = engine.analyzePitch(samples, fs, { method: 'ac' });
  const midAc = ac.frames[Math.floor(ac.frames.length / 2)];
  assert.ok(midAc.frequency !== null);
  assert.ok(Math.abs(midAc.frequency - 220) < 0.22);

  const cc = engine.analyzePitch(samples, fs, { method: 'cc' });
  const midCc = cc.frames[Math.floor(cc.frames.length / 2)];
  assert.ok(midCc.frequency !== null);
  assert.ok(Math.abs(midCc.frequency - 220) < 0.5);

  const fac = engine.analyzePitch(samples, fs, { method: 'filtered_ac' });
  const midFac = fac.frames[Math.floor(fac.frames.length / 2)];
  assert.ok(midFac.frequency !== null);
  assert.ok(Math.abs(midFac.frequency - 220) < 0.5);

  const silence = new Float32Array(fs * 0.5);
  const silentPitch = engine.analyzePitch(silence, fs);
  assert.ok(silentPitch.frames.every((f) => f.frequency === null));
});

test('analyzeFormants recovers F1=500 Hz and F2=1500 Hz (raw & tracked)', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const noiseVowel = makeNoiseVowel(500, 1500, 100, fs, 1.0);

  // Praat 6.1.38, To Formant (burg) with two formants and no resampling.
  const matched = engine.analyzeFormants(noiseVowel, fs, {
    maxNumFormants: 2,
    maxFormantFreq: fs / 2,
  });
  const meanB1 =
    matched.frames.reduce((sum, fr) => sum + fr.formants[0].bandwidth, 0) /
    matched.frames.length;
  assert.ok(Math.abs(meanB1 - 327.318) < 3.0, `meanB1=${meanB1}`);

  const raw = engine.analyzeFormants(noiseVowel, fs, {
    maxNumFormants: 5,
    maxFormantFreq: 5500,
  });
  assert.ok(raw.frames.length > 100);
  const interior = raw.frames.slice(40, raw.frames.length - 40);
  const f1Vals = interior
    .map((fr) => fr.formants[0]?.frequency)
    .filter((v) => typeof v === 'number');
  const f2Vals = interior
    .map((fr) => fr.formants[1]?.frequency)
    .filter((v) => typeof v === 'number');
  const meanF1 = f1Vals.reduce((a, b) => a + b, 0) / f1Vals.length;
  const meanF2 = f2Vals.reduce((a, b) => a + b, 0) / f2Vals.length;
  assert.ok(Math.abs(meanF1 - 500) < 55, `meanF1=${meanF1}`);
  assert.ok(Math.abs(meanF2 - 1500) < 90, `meanF2=${meanF2}`);

  const tracked = engine.analyzeFormants(noiseVowel, fs, {
    track: true,
    numTracks: 2,
  });
  assert.equal(tracked.frames.length, raw.frames.length);
  const trackedInterior = tracked.frames.slice(40, tracked.frames.length - 40);
  const trackedMeanF1 =
    trackedInterior.reduce((a, fr) => a + fr.formants[0].frequency, 0) /
    trackedInterior.length;
  const trackedMeanF2 =
    trackedInterior.reduce((a, fr) => a + fr.formants[1].frequency, 0) /
    trackedInterior.length;
  assert.ok(
    Math.abs(trackedMeanF1 - 500) < 70,
    `trackedMeanF1=${trackedMeanF1}`,
  );
  assert.ok(
    Math.abs(trackedMeanF2 - 1500) < 100,
    `trackedMeanF2=${trackedMeanF2}`,
  );
});

test('analyzeHarmonicity, analyzeSpectrogram, analyzeVoiceReport, analyzeSpectral', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const sine1k = makeSine(1000, fs, 0.5);
  const vowel = makeVowel(180, 220, fs, 1.2);

  const hnr = engine.analyzeHarmonicity(makeSine(220, fs, 1.0), fs);
  const short = makeSine(220, fs, 0.05);
  const cc = engine.analyzeHarmonicity(short, fs, { method: 'cc' });
  assert.equal(cc.values.length, 3);
  assert.deepEqual(cc, engine.analyzeHarmonicity(short, fs, {
    method: 'cc', periodsPerWindow: 1,
  }));
  assert.equal(engine.analyzeHarmonicity(short, fs, {
    method: 'cc', periodsPerWindow: 4.5,
  }).values.length, 0);
  assert.deepEqual(hnr, engine.analyzeHarmonicity(makeSine(220, fs, 1.0), fs, {
    method: 'ac', periodsPerWindow: 4.5,
  }));
  const voicedHnr = hnr.values.filter((v) => v !== null);
  assert.ok(voicedHnr.length > 10);
  assert.ok(voicedHnr[Math.floor(voicedHnr.length / 2)] > 20);

  const sg = engine.analyzeSpectrogram(sine1k, fs, { maxTimeColumns: 120 });
  assert.ok(sg.numberOfTimeFrames > 0 && sg.numberOfTimeFrames <= 120);
  assert.ok(sg.numberOfFrequencyBands > 0);
  const dbMatrix = spectrogramToDbMatrix(sg);
  assert.equal(dbMatrix.length, sg.numberOfFrequencyBands);

  // Verify buffer-backed spectrogram/filterbank/cepstrogram readout matches legacy JSON exports exactly.
  engine.writeSamples(sine1k);
  const sgLegacy = JSON.parse(
    engine.exports.analyze_spectrogram_json(fs, 0.005, 5000.0, 0.002, 20.0, 120),
  );
  assert.equal(sg.numberOfTimeFrames, sgLegacy.numberOfTimeFrames);
  assert.equal(sg.numberOfFrequencyBands, sgLegacy.numberOfFrequencyBands);
  assert.equal(sg.power.length, sgLegacy.power.length);
  for (let i = 0; i < sg.power.length; i++) {
    assert.ok(Math.abs(sg.power[i] - sgLegacy.power[i]) <= 1e-12 * Math.max(1, sgLegacy.power[i]));
  }

  // Verify graceful fallback to legacy *_json exports when an older WASM binary lacks *_meta_json.
  const legacyExports = { ...engine.exports };
  delete legacyExports.analyze_spectrogram_meta_json;
  delete legacyExports.analyze_cepstrogram_cpps_meta_json;
  delete legacyExports.analyze_cepstrogram_cpps_v2_meta_json;
  delete legacyExports.analyze_filterbank_spectrogram_meta_json;
  delete legacyExports.out_matrix_len;
  delete legacyExports.get_out_matrix;
  const legacyEngine = new NganEngine(legacyExports);
  const sgFallback = legacyEngine.analyzeSpectrogram(sine1k, fs, { maxTimeColumns: 120 });
  assert.equal(sgFallback.power.length, sg.power.length);
  const cppsFallback = legacyEngine.analyzeCpps(vowel, fs, {
    includeCepstrogram: true,
    maxTimeColumns: 100,
  });
  assert.ok(cppsFallback.cppsDb !== null && cppsFallback.cepstrogram !== null);
  const melFallback = legacyEngine.analyzeMelSpectrogram(sine1k, fs, { maxTimeColumns: 80 });
  assert.ok(melFallback.values.length > 0);
  const barkFallback = legacyEngine.analyzeBarkSpectrogram(sine1k, fs, { maxTimeColumns: 80 });
  assert.ok(barkFallback.values.length > 0);

  const spectral = engine.analyzeSpectral(sine1k, fs);
  assert.ok(spectral.centerOfGravityHz !== null);
  assert.ok(
    Math.abs(spectral.centerOfGravityHz - 1000) < 25,
    `CoG=${spectral.centerOfGravityHz}`,
  );
  assert.ok(spectral.ltas.values.length > 10);

  const voice = engine.analyzeVoiceReport(vowel, fs);
  assert.ok(voice.pulses.length > 50);
  assert.ok(voice.meanPitchHz !== null && voice.meanPitchHz > 160);
  assert.ok(voice.meanHnrDb !== null);
  assert.equal(voice.numberOfVoiceBreaks, 0);
  assert.ok(voice.fractionLocallyUnvoiced < 0.1);
  assert.ok(voice.degreeOfVoiceBreaks < 0.1);
  assert.ok(voice.jitter.localRel !== null);
  assert.ok(voice.shimmer.localRel !== null);

  const cppsRes = engine.analyzeCpps(vowel, fs, {
    includeCepstrogram: true,
    maxTimeColumns: 100,
  });
  assert.ok(cppsRes.cppsDb !== null && cppsRes.cppsDb > 5.0);
  assert.ok(cppsRes.cepstrogram !== null);
  assert.ok(cppsRes.cepstrogram.numberOfTimeFrames <= 100);

  const mfccRes = engine.analyzeMfcc(vowel, fs, { numberOfCoefficients: 12 });
  assert.ok(mfccRes.frames.length > 50);
  assert.equal(mfccRes.frames[0].coeffs.length, 12);

  const melSg = engine.analyzeMelSpectrogram(sine1k, fs, { maxTimeColumns: 80 });
  assert.ok(melSg.scale === 'mel' && melSg.numberOfFilters >= 10);
  assert.ok(melSg.numberOfTimeFrames <= 80);

  const barkSg = engine.analyzeBarkSpectrogram(sine1k, fs, { maxTimeColumns: 80 });
  assert.ok(barkSg.scale === 'bark' && barkSg.numberOfFilters >= 15);
  assert.ok(barkSg.numberOfTimeFrames <= 80);

  const stretched = engine.manipulatePsola(vowel, fs, {
    durationFactor: 1.3,
    pitchShiftSemitones: 3.0,
  });
  assert.ok(Math.abs(stretched.length - vowel.length * 1.3) < 128);
  const shiftedPitch = engine.analyzePitch(stretched, fs);
  const voicedShifted = shiftedPitch.frames.filter((f) => f.frequency !== null);
  const meanShifted =
    voicedShifted.reduce((s, f) => s + f.frequency, 0) / voicedShifted.length;
  // Original vowel glides 180->220 (~200 Hz); +3 semitones (~1.189x) -> ~238 Hz.
  assert.ok(meanShifted > 220 && meanShifted < 260, `meanShifted=${meanShifted}`);
});

test('analyzeTextGridSegments parses TextGrid and handles errors', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const samples = makeSine(220, fs, 1.0);
  const tg = `File type = "ooTextFile"
Object class = "TextGrid"
xmin = 0
xmax = 1.0
tiers? <exists>
size = 1
item []:
    item [1]:
        class = "IntervalTier"
        name = "vowels"
        xmin = 0
        xmax = 1.0
        intervals: size = 1
        intervals [1]:
            xmin = 0.2
            xmax = 0.8
            text = "a"
`;
  const segs = engine.analyzeTextGridSegments(samples, fs, tg, {
    tierName: 'vowels',
  });
  assert.equal(segs.length, 1);
  assert.equal(segs[0].label, 'a');
  assert.equal(segs[0].trajectory.length, 3);
  assert.ok(segs[0].f0Mean !== null && Math.abs(segs[0].f0Mean - 220) < 1);
  assert.ok(segs[0].intensityMean !== null);

  assert.throws(
    () => engine.analyzeTextGridSegments(samples, fs, 'invalid textgrid'),
    /TextGrid line/,
  );
});

test('NganStreamSession handles incremental 128-sample chunks via WASM ring buffer', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const vowel = makeVowel(180, 240, fs, 1.5);
  const emitted = [];

  const session = engine.createStreamSession({
    sampleRate: fs,
    historyDurationSeconds: 3.0,
    windowDurationSeconds: 0.08,
    hopDurationSeconds: 0.025,
    onFrame: (frame) => emitted.push(frame),
  });

  // Feed in 128-sample AudioWorklet render quanta
  for (let offset = 0; offset < vowel.length; offset += 128) {
    const chunk = new Float32Array(
      vowel.subarray(offset, Math.min(vowel.length, offset + 128)),
    );
    session.pushSamples(chunk);
  }

  assert.equal(session.bufferedSamples, vowel.length);
  assert.equal(session.totalSamples, vowel.length);
  assert.ok(emitted.length >= 45, `expected >= 45 frames, got ${emitted.length}`);

  let prevTime = -1;
  let voicedCount = 0;
  for (const frame of emitted) {
    assert.ok(frame.time > prevTime);
    prevTime = frame.time;
    assert.ok(frame.rms > 0);
    assert.ok(frame.intensityDb !== null && Number.isFinite(frame.intensityDb));
    if (frame.pitch.frequency !== null) {
      voicedCount += 1;
      assert.ok(frame.pitch.frequency > 150 && frame.pitch.frequency < 270);
    }
  }
  assert.ok(voicedCount >= 35, `expected >= 35 voiced frames, got ${voicedCount}`);

  const last = emitted[emitted.length - 1];
  assert.ok(last.formants.length >= 2);
  assert.ok(Math.abs(last.formants[0].frequency - 500) < 120);
  assert.ok(Math.abs(last.formants[1].frequency - 1500) < 160);

  const recent = session.getRecentSamples(0.5);
  assert.equal(recent.length, 8000);
  assert.ok(Math.abs(recent[recent.length - 1] - vowel[vowel.length - 1]) < 1e-6);

  const fullRecent = session.analyzeRecentHistory(1.0, { spectrogram: true });
  assert.equal(fullRecent.sampleRate, fs);
  assert.ok(fullRecent.pitch.frames.length > 50);
  assert.ok(fullRecent.spectrogram && fullRecent.spectrogram.numberOfTimeFrames > 0);

  session.reset();
  assert.equal(session.bufferedSamples, 0);
  assert.equal(session.totalSamples, 0);
});

test('sessions on one engine keep independent samples, hop counters and analysis buffers', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const input = makeSine(220, fs, 0.08);
  const a = engine.createStreamSession({ sampleRate: fs, windowDurationSeconds: 0.08 });
  assert.equal(a.pushSamples(input.subarray(0, 800)).length, 0);
  const b = engine.createStreamSession({ sampleRate: fs, windowDurationSeconds: 0.05 });
  b.pushSamples([9, 8]);
  assert.equal(a.totalSamples, 800);
  assert.equal(a.pushSamples(input.subarray(800)).length, 1);
  assert.deepEqual(b.getRecentSamples(), Float64Array.of(9, 8));
  engine.writeSamples([1, 2, 3]);
  b.reset();
  assert.equal(b.bufferedSamples, 0);
  assert.equal(a.totalSamples, input.length);
  assert.deepEqual(a.getRecentSamples(), input);
  assert.equal(engine.exports.samples_len(), 3);
  assert.equal(engine.exports.get_sample(0), 1);

  // Emulate a raw WASM instance for which the SDK has no module factory.
  const raw = new NganEngine({
    ...engine.exports,
    ring_reset: (capacity) => engine.exports.ring_reset(capacity),
  });
  const first = raw.createStreamSession();
  first.pushSamples([4, 5]);
  assert.throws(() => raw.createStreamSession(), /already has a stream session/);
  assert.deepEqual(first.getRecentSamples(), Float64Array.of(4, 5));
});

test('sliding windows match fresh analysis after wrapping, history reads and silence', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const session = engine.createStreamSession({
    sampleRate: fs, windowDurationSeconds: 0.08, historyDurationSeconds: 0.11,
    hopDurationSeconds: 0.08,
  });
  const center = values => values[Math.floor(values.length / 2)];
  for (const x of [makeVowel(180, 190, fs, 0.08), new Float64Array(1280),
    makeSine(310, fs, 0.08), makeVowel(230, 250, fs, 0.08)]) {
    const [frame] = session.pushSamples(x);
    const { frequency, strength } = center(engine.analyzePitch(x, fs).frames);
    assert.deepEqual(frame.pitch, { frequency, strength });
    assert.equal(frame.intensityDb, center(engine.analyzeIntensity(x, fs).values));
    assert.deepEqual(frame.formants, center(engine.analyzeFormants(x, fs).frames).formants);
    assert.deepEqual(session.getRecentSamples(0.08), x);
    assert.deepEqual(session.analyzeLatestFrame(), frame);
  }
});

test('AudioWorklet processor downsamples 48 kHz stereo to 16 kHz mono hops cleanly', async () => {
  const engine = await enginePromise;
  const posted = [];
  let registeredName = null;
  let ProcessorClass = null;

  class MockAudioWorkletProcessor {
    constructor() {
      this.port = {
        onmessage: null,
        postMessage(msg) {
          posted.push(msg);
        },
      };
    }
  }

  const sandbox = {
    AudioWorkletProcessor: MockAudioWorkletProcessor,
    sampleRate: 48000,
    Float32Array,
    Math,
    JSON,
    registerProcessor(name, ctor) {
      registeredName = name;
      ProcessorClass = ctor;
    },
  };

  vm.runInNewContext(getWorkletProcessorSource(), sandbox);
  assert.equal(registeredName, NGAN_WORKLET_PROCESSOR_NAME);
  assert.ok(ProcessorClass !== null);

  const proc = new ProcessorClass({
    processorOptions: { targetSampleRate: 16000, hopSamples: 400 },
  });

  // Feed 0.5 s of 48 kHz stereo 220 Hz sine in 128-sample render quanta
  const inRate = 48000;
  const totalIn = inRate * 0.5;
  for (let off = 0; off < totalIn; off += 128) {
    const len = Math.min(128, totalIn - off);
    const chL = new Float32Array(len);
    const chR = new Float32Array(len);
    for (let i = 0; i < len; i++) {
      const s = Math.sin((2 * Math.PI * 220 * (off + i)) / inRate);
      chL[i] = s;
      chR[i] = s;
    }
    const keepAlive = proc.process([[chL, chR]], [[]], {});
    assert.equal(keepAlive, true);
  }

  assert.ok(posted.length >= 18, `expected >= 18 hops, got ${posted.length}`);
  assert.equal(posted[0].type, 'samples');
  assert.equal(posted[0].sampleRate, 16000);
  assert.equal(posted[0].samples.length, 400);

  const combined = new Float32Array(posted.length * 400);
  for (let i = 0; i < posted.length; i++) {
    combined.set(posted[i].samples, i * 400);
  }

  const pt = engine.analyzePitch(combined, 16000);
  const voiced = pt.frames.filter((f) => f.frequency !== null);
  assert.ok(voiced.length > 10);
  const midF0 = voiced[Math.floor(voiced.length / 2)].frequency;
  assert.ok(Math.abs(midF0 - 220) < 1.0, `expected ~220 Hz, got ${midF0}`);

  // Verify pause / resume control
  const countBeforePause = posted.length;
  proc.port.onmessage({ data: { type: 'pause' } });
  const dummy = new Float32Array(128);
  for (let k = 0; k < 20; k++) proc.process([[dummy]], [[]], {});
  assert.equal(posted.length, countBeforePause);
  proc.port.onmessage({ data: { type: 'resume' } });
  proc.port.onmessage({ data: { type: 'reset' } });
});

test('Float64RingBuffer, resampleSinc, and psychoacoustic scales', () => {
  const rb = new Float64RingBuffer(4);
  rb.pushChunk([1, 2, 3, 4, 5, 6]);
  assert.equal(rb.length, 4);
  assert.equal(rb.totalPushed, 6);
  assert.deepEqual(Array.from(rb.readLatest(4)), [3, 4, 5, 6]);
  assert.deepEqual(Array.from(rb.readLatest(2)), [5, 6]);
  rb.clear();
  assert.equal(rb.length, 0);

  const s48 = makeSine(440, 48000, 0.25);
  const s16 = resampleSinc(s48, 48000, 16000);
  assert.equal(s16.length, 4000);

  assert.ok(Math.abs(semitonesToHz(hzToSemitones(220)) - 220) < 1e-9);
  assert.ok(Math.abs(erbToHz(hzToErb(1000)) - 1000) < 1e-6);
  assert.ok(Math.abs(melToHz(hzToMel(1000)) - 1000) < 1e-6);
  assert.ok(Math.abs(barkToHz(hzToBark(1000)) - 1000) < 1e-6);
});

test('planAudioChunks, analyzeLongAudio, and streamLongAudio handle chunking, progress, and abort', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const longVowel = makeVowel(180, 240, fs, 3.0);

  const plan = planAudioChunks(longVowel.length, fs, {
    chunkDurationSeconds: 1.0,
    overlapDurationSeconds: 0.2,
  });
  assert.equal(plan.length, 3);
  assert.equal(plan[0].sliceStartSample, 0);
  assert.equal(plan[0].coreEndSample, fs);
  assert.ok(plan[1].sliceStartSample < plan[1].coreStartSample);
  assert.ok(plan[1].sliceEndSample > plan[1].coreEndSample);

  const progressEvents = [];
  const chunkEvents = [];
  const res = await engine.analyzeLongAudio(longVowel, fs, {
    chunkDurationSeconds: 1.0,
    overlapDurationSeconds: 0.25,
    pitch: { method: 'filtered_ac' },
    formants: true,
    spectrogram: true,
    melSpectrogram: true,
    mfcc: true,
    onProgress(p) {
      progressEvents.push(p);
    },
    onChunk(chunk) {
      chunkEvents.push(chunk);
    },
  });

  assert.equal(res.totalChunks, 3);
  assert.equal(res.chunks.length, 3);
  assert.equal(progressEvents.length, 3);
  assert.equal(chunkEvents.length, 3);
  assert.equal(progressEvents[2].percent, 100);
  assert.ok(progressEvents[0].percent < progressEvents[1].percent);

  assert.ok(res.pitch && res.pitch.frames.length > 180);
  for (let i = 1; i < res.pitch.frames.length; i++) {
    assert.ok(
      res.pitch.frames[i].time > res.pitch.frames[i - 1].time,
      `non-monotonic pitch frame time at ${i}`,
    );
  }
  assert.ok(res.intensity && res.intensity.values.length > 250);
  assert.ok(res.formants && res.formants.frames.length > 300);
  assert.ok(res.spectrogram && res.spectrogram.numberOfTimeFrames > 500);
  assert.ok(res.melSpectrogram && res.melSpectrogram.numberOfTimeFrames > 300);
  assert.ok(res.mfcc && res.mfcc.frames.length > 300);

  const streamed = [];
  for await (const chunk of engine.streamLongAudio(longVowel, fs, {
    chunkDurationSeconds: 1.5,
    overlapDurationSeconds: 0.2,
  })) {
    streamed.push(chunk);
  }
  assert.equal(streamed.length, 2);
  assert.equal(streamed[0].startTime, 0);
  assert.equal(streamed[1].endTime, 3.0);

  // Verify AbortSignal stops mid-stream
  const ac = new AbortController();
  await assert.rejects(
    engine.analyzeLongAudio(longVowel, fs, {
      chunkDurationSeconds: 1.0,
      signal: ac.signal,
      onProgress(p) {
        if (p.chunkIndex === 0) ac.abort();
      },
    }),
    { name: 'AbortError' },
  );
});

const chunkOptions = {
  intensity: false, pitch: false, formants: false, yieldBetweenChunks: false,
  chunkDurationSeconds: 1, overlapDurationSeconds: 0.25,
};

test('a voice break crossing a chunk boundary is counted once, regardless of padding', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const x = makeSine(220, fs, 2);
  x.fill(0, 0.9 * fs, 1.1 * fs);
  const full = engine.analyzeVoiceReport(x, fs);
  assert.equal(full.numberOfVoiceBreaks, 1);
  for (const overlapDurationSeconds of [0, 0.05, 0.25, 0.5]) {
    const { voiceReport } = await engine.analyzeLongAudio(x, fs, {
      ...chunkOptions, overlapDurationSeconds, voiceReport: true,
    });
    assert.equal(voiceReport.numberOfVoiceBreaks, 1);
    assert.ok(Math.abs(voiceReport.degreeOfVoiceBreaks - full.degreeOfVoiceBreaks) < 1e-9);
  }
  const silent = await engine.analyzeLongAudio(new Float64Array(x.length), fs, {
    ...chunkOptions, voiceReport: true,
  });
  assert.equal(silent.voiceReport.numberOfVoiceBreaks, 0);
  assert.equal(silent.voiceReport.degreeOfVoiceBreaks, 1);
  assert.equal(silent.voiceReport.fractionLocallyUnvoiced, 1);
  assert.equal(silent.voiceReport.meanPitchHz, null);
  assert.equal(silent.voiceReport.meanHnrDb, null);
  for (const group of ['jitter', 'shimmer'])
    for (const value of Object.values(silent.voiceReport[group])) assert.equal(value, null);
});

test('voice statistics use eligible core observations despite unequal voicing and overlap', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  // Equal chunk lengths, but the first has four times as much voiced audio.
  // Duration weighting would give about 225 Hz instead of 180 Hz.
  const samples = Float64Array.from({ length: 4*fs }, (_, i) => {
    const t = i/fs;
    return 0.4*Math.sin(2*Math.PI*t*(t < 2 ? 150 : t >= 3.5 ? 300 : 0));
  });
  const ref = engine.analyzeVoiceReport(samples, fs);
  assert.ok(Math.abs(ref.meanPitchHz - 180) < 1);
  const check = report => {
    assert.equal(report.pulses.length, ref.pulses.length);
    assert.equal(report.numberOfVoiceBreaks, ref.numberOfVoiceBreaks);
    for (const key of ['meanPitchHz', 'meanHnrDb', 'fractionLocallyUnvoiced', 'degreeOfVoiceBreaks']) {
      assert.ok(Number.isFinite(report[key]) && Math.abs(report[key] - ref[key]) < 1e-9, key);
    }
    for (const group of ['jitter', 'shimmer']) {
      for (const [key, expected] of Object.entries(ref[group])) {
        const value = report[group][key];
        assert.ok(Number.isFinite(value) && Math.abs(value - expected) < 1e-10, group + '.' + key);
      }
    }
  };
  for (const overlapDurationSeconds of [0, 0.1, 0.5]) {
    // Voice Report has its own AC pitch cache, even when callers request CC.
    const opts = { ...chunkOptions, chunkDurationSeconds: 2, overlapDurationSeconds,
      voiceReport: true, pitch: overlapDurationSeconds ? false : { method: 'cc' },
      retainChunks: overlapDurationSeconds !== 0.5 };
    const result = await engine.analyzeLongAudio(samples, fs, opts);
    check(result.voiceReport);
    if (opts.retainChunks) {
      const [a, b] = result.chunks;
      assert.ok(a.voiceTotals.pitch[1] > 3*b.voiceTotals.pitch[1]);
      check(mergeChunkAnalyses(structuredClone(result.chunks), fs, 4).voiceReport);
    } else {
      assert.deepEqual(result.chunks, []);
    }
  }
});

test('shimmer omits one final amplitude even across a completely silent chunk', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const samples = Float64Array.from({ length: 3*fs }, (_, i) => {
    const t = i/fs;
    const amplitude = t < 0.64 ? 0.12 : t > 2.25 ? 0.4 : 0;
    return amplitude * (1 + 0.1*Math.sin(t*55)) * Math.sin(2*Math.PI*200*t);
  });
  const { shimmer } = engine.analyzeVoiceReport(samples, fs);
  const { voiceReport, chunks } = await engine.analyzeLongAudio(samples, fs, {
    ...chunkOptions, voiceReport: true, overlapDurationSeconds: 0,
  });
  assert.equal(chunks[1].voiceReport.shimmer.localRel, null);
  for (const [key, value] of Object.entries(shimmer)) {
    assert.ok(Math.abs(voiceReport.shimmer[key] - value) < 1e-10, key);
  }
});

test('chunked frames use the same symmetric grid as a single analysis', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const x = makeSine(220, fs, 3);
  const pitch = { method: 'filtered_ac' };
  const full = engine.analyzePitch(x, fs, pitch);
  const merged = await engine.analyzeLongAudio(x, fs, { ...chunkOptions, pitch });
  assert.equal(merged.pitch.frames.length, full.frames.length);
  assert.equal(merged.pitch.dt, full.dt);
  for (const [i, frame] of merged.pitch.frames.entries()) {
    assert.ok(Math.abs(frame.time - (full.t1 + i * full.dt)) < 1e-9, `frame ${i}`);
  }

  // Odd input length, non-integral resampling ratio, requested overlap = 0.
  // Check the samples used for measurements as well as the timestamps.
  const odd = makeVowel(170, 260, fs, 2.1 + 1 / fs);
  assert.equal(odd.length, 33601);
  const opts = {
    ...chunkOptions, chunkDurationSeconds: 0.3001, overlapDurationSeconds: 0,
    pitch: { method: 'cc' }, intensity: true, formants: true, mfcc: true,
  };
  const ref = engine.analyze(odd, fs, opts);
  const actual = await engine.analyzeLongAudio(odd, fs, opts);
  assert.deepEqual(actual.intensity.values, ref.intensity.values);
  for (const key of ['pitch', 'formants', 'mfcc']) {
    assert.equal(actual[key].frames.length, ref[key].frames.length, key);
    assert.equal(actual[key].dt, ref[key].dt);
    for (const [i, frame] of actual[key].frames.entries()) {
      assert.ok(Math.abs(frame.time - ref[key].frames[i].time) < 1e-9, `${key} ${i}`);
      if (key === 'formants') assert.deepEqual(frame.formants, ref[key].frames[i].formants);
      if (key === 'mfcc') {
        assert.deepEqual(frame.coeffs, ref[key].frames[i].coeffs);
        assert.equal(frame.c0, ref[key].frames[i].c0);
      }
    }
  }
});

test('CC includes the preceding sample when a frame is exactly on a chunk boundary', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const x = Float64Array.from({ length: fs / 2 }, (_, i) => {
    const t = i / fs;
    return 0.5 * Math.sin(2 * Math.PI * (170 + 50 * t) * t)
      + 0.01 * Math.sin(2 * Math.PI * (1770 + 490 * t) * t);
  });
  const options = {
    ...chunkOptions, chunkDurationSeconds: 0.125, overlapDurationSeconds: 0,
    pitch: { method: 'cc', pitchFloor: 100, timeStep: 0.005 },
    harmonicity: { method: 'cc', minPitch: 100, timeStep: 0.005 },
  };
  const full = engine.analyze(x, fs, options);
  const merged = await engine.analyzeLongAudio(x, fs, options);
  assert.equal(full.pitch.frames[23].time, options.chunkDurationSeconds);
  assert.deepEqual(merged.pitch.frames.map(f => f.frequency), full.pitch.frames.map(f => f.frequency));
  assert.deepEqual(merged.harmonicity.values, full.harmonicity.values);
});

function assertMatrixMatches(actual, expected) {
  assert.equal(actual.numberOfTimeFrames, expected.numberOfTimeFrames);
  assert.equal(actual.dt, expected.dt);
  assert.ok(Math.abs(actual.t1 - expected.t1) < 1e-9);
  const a = actual.power ?? actual.values;
  const b = expected.power ?? expected.values;
  assert.equal(a.length, b.length);
  let maxError = 0;
  for (let i = 0; i < a.length; i++) {
    maxError = Math.max(maxError, Math.abs(a[i] - b[i]) / Math.max(1, Math.abs(b[i])));
  }
  assert.ok(maxError < 1e-9, `matrix error ${maxError}`);
}

test('time caps use one stride and average linear power across chunk boundaries', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const x = makeSine(220, fs, 2.1);
  for (let i = fs; i < 2 * fs; i++) x[i] *= 0.03;
  for (const maxTimeColumns of [100, 1]) {
    const spectrogram = { maxTimeColumns };
    const ref = engine.analyzeSpectrogram(x, fs, spectrogram);
    const chunks = [];
    for await (const chunk of engine.streamLongAudio(x, fs, { ...chunkOptions, spectrogram })) {
      chunks.push(chunk);
    }
    const { spectrogram: grid, duration } = mergeChunkAnalyses(chunks, fs, x.length / fs);
    assert.ok(grid.numberOfTimeFrames <= maxTimeColumns);
    assert.ok(grid.t1 + (grid.numberOfTimeFrames - 1) * grid.dt <= duration);
    assertMatrixMatches(grid, ref);
  }
});

test('CPPS keeps both endpoint frames on native and rounded resampling grids', async () => {
  const engine = await enginePromise;
  for (const fs of [10000, 44100, 48000]) {
    const samples = Float64Array.from({ length: Math.round(0.496 * fs) },
      (_, i) => Math.sin(0.08*i) + 0.05*Math.sin(i*i));
    const cpps = { fitMethod: 'least_squares', includeCepstrogram: true };
    const full = engine.analyzeCpps(samples, fs, cpps);
    const result = await engine.analyzeLongAudio(samples, fs, {
      ...chunkOptions, cpps, chunkDurationSeconds: 0.159, overlapDurationSeconds: 0,
    });
    assert.equal(result.chunks.reduce((n, c) => n + c.cppCount, 0), full.cepstrogram.numberOfTimeFrames);
    assertMatrixMatches(result.cpps.cepstrogram, full.cepstrogram);
    assert.ok(Math.abs(result.cpps.cppsDb - full.cppsDb) < 1e-8);
  }
});

test('worker chunks preserve capped Mel, Bark and cepstral matrices on a short last chunk', async () => {
  const engine = await enginePromise;
  const pool = await createNganWorkerPool({ poolSize: 2 });
  try {
    const fs = 44100;
    const x = makeSine(220, fs, 0.76);
    const cap = { maxTimeColumns: 17 };
    const opts = {
      ...chunkOptions, chunkDurationSeconds: 0.24, overlapDurationSeconds: 0,
      spectrogram: cap, melSpectrogram: cap, barkSpectrogram: cap,
      cpps: { ...cap, timeStep: 0.01, includeCepstrogram: true },
    };
    const ref = engine.analyze(x, fs, opts);
    const actual = await pool.analyzeLongAudio(x, fs, opts);
    for (const key of ['spectrogram', 'melSpectrogram', 'barkSpectrogram']) {
      assertMatrixMatches(actual[key], ref[key]);
    }
    assertMatrixMatches(actual.cpps.cepstrogram, ref.cpps.cepstrogram);
    assert.ok(actual.cpps.cepstrogram.power.every(v => Number.isFinite(v) && v >= 0));
    assert.ok(Number.isFinite(actual.cpps.cppsDb));
    assert.ok(Math.abs(actual.cpps.cppsDb - ref.cpps.cppsDb) < 1e-8);
    assert.ok(actual.chunks.reduce((n, c) => n + c.cppCount, 0) > cap.maxTimeColumns);
  } finally {
    await pool.terminate();
  }
});

test('retainChunks=false writes matrices in order without changing results or callbacks', async () => {
  const engine = await enginePromise;
  const pool = await createNganWorkerPool({ poolSize: 2 });
  try {
    const fs = 11025;
    const x = makeVowel(180, 240, fs, 0.83);
    const opts = {
      ...chunkOptions, chunkDurationSeconds: 0.2, overlapDurationSeconds: 0.04,
      pitch: true, intensity: true, mfcc: true, voiceReport: true, spectral: true,
      spectrogram: true, melSpectrogram: { maxTimeColumns: 13 },
      barkSpectrogram: { maxTimeColumns: 1 },
      cpps: { includeCepstrogram: true, timeStep: 0.01, maxTimeColumns: 17 },
    };
    const expected = await engine.analyzeLongAudio(x, fs, opts);
    assert.equal(expected.chunks.length, 5);
    for (const client of [engine, pool]) {
      const seen = [];
      const actual = await client.analyzeLongAudio(x, fs, {
        ...opts, retainChunks: false, onChunk: chunk => seen.push(chunk),
      });
      assert.deepEqual(actual, { ...expected, chunks: [] });
      assert.deepEqual(seen.map(c => c.chunkIndex), [0, 1, 2, 3, 4]);
      assert.deepEqual(seen[0].spectrogram.power, expected.chunks[0].spectrogram.power);
      const abort = new AbortController();
      await assert.rejects(client.analyzeLongAudio(x, fs, {
        ...opts, retainChunks: false, signal: abort.signal, onChunk: () => abort.abort(),
      }), { name: 'AbortError' });
    }
    const raw = await engine.analyzeLongAudio(x, fs, {
      ...chunkOptions, spectrogram: true, retainChunks: false, mergeResults: false,
    });
    assert.equal(raw.chunks.length, 1);
    assert.equal(raw.spectrogram, undefined);
  } finally {
    await pool.terminate();
  }
});

test('merged spectral centroid weights core energy even with different FFT lengths', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  for (const duration of [2, 1.25]) {
    const x = makeSine(200, fs, duration);
    x.set(makeSine(2000, fs, duration - 1).map(v => 0.1 * v), fs);
    const full = engine.analyzeSpectral(x, fs);
    for (const overlapDurationSeconds of [0, 0.5]) {
      const { spectral } = await engine.analyzeLongAudio(x, fs, {
        ...chunkOptions, overlapDurationSeconds, spectral: true,
      });
      assert.ok(Math.abs(spectral.centerOfGravityHz - full.centerOfGravityHz) < 2);
      assert.ok(Math.abs(spectral.centerOfGravityWeight / full.centerOfGravityWeight - 1) < 1e-9);
    }
  }

  // Only the chosen frequency band contributes to the centroid denominator.
  // Put each tone exactly on an FFT bin so there is no out-of-band leakage.
  const rate = 8192;
  const x = makeSine(256, rate, 2);
  x.set(makeSine(2048, rate, 1).map(v => 0.1 * v), rate);
  const band = { power: 1, fmin: 1024, fmax: 3072 };
  const { spectral } = await engine.analyzeLongAudio(x, rate, { ...chunkOptions, spectral: band });
  assert.ok(Math.abs(spectral.centerOfGravityHz - 2048) < 1e-6);
  const silent = await engine.analyzeLongAudio(new Float64Array(x.length), rate, {
    ...chunkOptions, spectral: true,
  });
  assert.equal(silent.spectral.centerOfGravityHz, null);
  assert.equal(silent.spectral.centerOfGravityWeight, 0);
});

test('createNganWorker runs single RPCs, analyzeLongAudio with onProgress, and streamLongAudio off-thread', async () => {
  const worker = await createNganWorker();
  try {
    const fs = 16000;
    const vowel = makeVowel(180, 240, fs, 2.5);

    const pitchRes = await worker.analyzePitch(vowel, fs, {
      method: 'filtered_ac',
    });
    const voiced = pitchRes.frames.filter((f) => f.frequency !== null);
    assert.ok(voiced.length > 100);

    const cppsRes = await worker.analyzeCpps(vowel, fs);
    assert.ok(cppsRes.cppsDb !== null && cppsRes.cppsDb > 5.0);

    const psolaRes = await worker.manipulatePsola(vowel, fs, {
      durationFactor: 1.2,
      pitchShiftSemitones: 2.0,
    });
    assert.ok(psolaRes instanceof Float64Array);
    assert.ok(Math.abs(psolaRes.length - vowel.length * 1.2) < 128);

    const workerProgress = [];
    const workerChunks = [];
    const longRes = await worker.analyzeLongAudio(vowel, fs, {
      chunkDurationSeconds: 1.0,
      overlapDurationSeconds: 0.2,
      harmonicity: true,
      barkSpectrogram: true,
      onProgress(p) {
        workerProgress.push(p);
      },
      onChunk(c) {
        workerChunks.push(c);
      },
    });
    assert.equal(longRes.totalChunks, 3);
    assert.equal(workerProgress.length, 3);
    assert.equal(workerProgress[2].percent, 100);
    assert.equal(workerChunks.length, 3);
    assert.ok(longRes.harmonicity && longRes.harmonicity.values.length > 150);
    assert.ok(longRes.barkSpectrogram && longRes.barkSpectrogram.numberOfTimeFrames > 200);

    const streamedChunks = [];
    for await (const chunk of worker.streamLongAudio(vowel, fs, {
      chunkDurationSeconds: 1.25,
      overlapDurationSeconds: 0.2,
    })) {
      streamedChunks.push(chunk);
    }
    assert.equal(streamedChunks.length, 2);
  } finally {
    await worker.terminate();
  }
});

test('NganEngine.analyze reuses intermediate results for pitch+harmonicity+voiceReport, formants+cpps, and mel+bark+mfcc', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  const vowel = makeVowel(180, 220, fs, 1.0);

  // 1) pitch + harmonicity + voiceReport
  const voiceBundle = engine.analyze(vowel, fs, {
    pitch: { pitchFloor: 75, pitchCeiling: 600 },
    harmonicity: { minPitch: 75 },
    voiceReport: { pitchFloor: 75, pitchCeiling: 600 },
  });
  const voiceStats = engine.getCacheStats();
  assert.ok(
    voiceStats.hits >= 3,
    `expected >= 3 intermediate cache hits (global_stats + pitch + harmonicity), got ${voiceStats.hits}`,
  );
  assert.ok(voiceBundle.pitch && voiceBundle.harmonicity && voiceBundle.voiceReport);

  const refPitch = engine.analyzePitch(vowel, fs, { pitchFloor: 75, pitchCeiling: 600 });
  const refHnr = engine.analyzeHarmonicity(vowel, fs, { minPitch: 75 });
  const refVr = engine.analyzeVoiceReport(vowel, fs, { pitchFloor: 75, pitchCeiling: 600 });
  assert.deepEqual(voiceBundle.pitch, refPitch);
  assert.deepEqual(voiceBundle.harmonicity, refHnr);
  assert.deepEqual(voiceBundle.voiceReport, refVr);

  // 2) formants + cpps (matching 5000 Hz cutoff -> shared resampling + pre-emphasis)
  const formantCpps = engine.analyze(vowel, fs, {
    formants: { maxFormantFreq: 5000, preEmphasisFrom: 50 },
    cpps: { maximumFrequency: 5000, preEmphasisFrom: 50 },
  });
  const fcStats = engine.getCacheStats();
  assert.ok(
    fcStats.hits >= 1,
    `expected >= 1 intermediate cache hit between formants & cpps, got ${fcStats.hits}`,
  );
  assert.ok(formantCpps.formants && formantCpps.cpps);

  const refFormants = engine.analyzeFormants(vowel, fs, {
    maxFormantFreq: 5000,
    preEmphasisFrom: 50,
  });
  const refCpps = engine.analyzeCpps(vowel, fs, {
    maximumFrequency: 5000,
    preEmphasisFrom: 50,
  });
  assert.deepEqual(formantCpps.formants, refFormants);
  assert.deepEqual(formantCpps.cpps, refCpps);

  // 3) melSpectrogram + barkSpectrogram + mfcc (shared STFT pass + MelSpectrogram->MFCC)
  const fbBundle = engine.analyze(vowel, fs, {
    melSpectrogram: true,
    barkSpectrogram: true,
    mfcc: { numberOfCoefficients: 12 },
  });
  const fbStats = engine.getCacheStats();
  assert.ok(
    fbStats.hits >= 3,
    `expected >= 3 intermediate cache hits for mel+bark+mfcc, got ${fbStats.hits}`,
  );
  assert.ok(fbBundle.melSpectrogram && fbBundle.barkSpectrogram && fbBundle.mfcc);

  const refMel = engine.analyzeMelSpectrogram(vowel, fs);
  const refBark = engine.analyzeBarkSpectrogram(vowel, fs);
  const refMfcc = engine.analyzeMfcc(vowel, fs, { numberOfCoefficients: 12 });
  assert.equal(fbBundle.melSpectrogram.values.length, refMel.values.length);
  for (let i = 0; i < refMel.values.length; i++) {
    assert.ok(Math.abs(fbBundle.melSpectrogram.values[i] - refMel.values[i]) < 1e-11);
  }
  assert.equal(fbBundle.barkSpectrogram.values.length, refBark.values.length);
  for (let i = 0; i < refBark.values.length; i++) {
    assert.ok(Math.abs(fbBundle.barkSpectrogram.values[i] - refBark.values[i]) < 1e-11);
  }
  assert.deepEqual(fbBundle.mfcc, refMfcc);

  // 4) clearCache resets stats
  engine.clearCache();
  assert.deepEqual(engine.getCacheStats(), { hits: 0, misses: 0 });
});

test('createNganWorkerPool runs parallel RPCs, dependency-grouped analyze, parallel long-audio chunks, and abort', async () => {
  const engine = await enginePromise;
  const pool = await createNganWorkerPool({ poolSize: 3 });
  assert.ok(pool instanceof NganWorkerPool);
  assert.ok(pool instanceof NganWorkerClient);
  assert.equal(pool.poolSize, 3);

  try {
    const fs = 16000;
    const vowel = makeVowel(180, 230, fs, 2.0);

    // 1) Parallel independent RPCs
    const [pRes, fRes, cRes, sRes] = await Promise.all([
      pool.analyzePitch(vowel, fs),
      pool.analyzeFormants(vowel, fs, { maxFormantFreq: 5000 }),
      pool.analyzeCpps(vowel, fs, { maximumFrequency: 5000 }),
      pool.analyzeSpectral(vowel, fs),
    ]);
    assert.deepEqual(pRes, engine.analyzePitch(vowel, fs));
    assert.deepEqual(fRes, engine.analyzeFormants(vowel, fs, { maxFormantFreq: 5000 }));
    assert.deepEqual(cRes, engine.analyzeCpps(vowel, fs, { maximumFrequency: 5000 }));
    assert.deepEqual(sRes, engine.analyzeSpectral(vowel, fs));

    // 2) Dependency-grouped parallel multi-analysis (matches main-thread analyze exactly)
    const multiOpts = {
      intensity: true,
      pitch: { pitchFloor: 75, pitchCeiling: 600 },
      harmonicity: { minPitch: 75 },
      voiceReport: { pitchFloor: 75, pitchCeiling: 600 },
      formants: { maxFormantFreq: 5000 },
      cpps: { maximumFrequency: 5000 },
      melSpectrogram: true,
      barkSpectrogram: true,
      mfcc: { numberOfCoefficients: 12 },
      spectrogram: { maxTimeColumns: 120 },
      spectral: true,
    };
    const [poolMulti, mainMulti] = [
      await pool.analyze(vowel, fs, multiOpts),
      engine.analyze(vowel, fs, multiOpts),
    ];
    assert.deepEqual(poolMulti, mainMulti);

    // 3) Parallel chunked long-audio with cpps & voiceReport + strict ordering
    const longAudio = makeVowel(170, 240, fs, 4.0);
    const longOpts = {
      chunkDurationSeconds: 1.0,
      overlapDurationSeconds: 0.2,
      pitch: true,
      harmonicity: true,
      voiceReport: true,
      formants: { maxFormantFreq: 5000 },
      cpps: { maximumFrequency: 5000 },
      melSpectrogram: true,
      mfcc: true,
    };
    const progressPercents = [];
    const poolLong = await pool.analyzeLongAudio(longAudio, fs, {
      ...longOpts,
      onProgress(p) {
        progressPercents.push(p.percent);
      },
    });
    const mainLong = await engine.analyzeLongAudio(longAudio, fs, longOpts);
    assert.equal(poolLong.totalChunks, 4);
    assert.equal(progressPercents.length, 4);
    for (let i = 1; i < progressPercents.length; i++) {
      assert.ok(progressPercents[i] > progressPercents[i - 1]);
    }
    assert.equal(progressPercents[3], 100);
    assert.deepEqual(poolLong.pitch, mainLong.pitch);
    assert.deepEqual(poolLong.harmonicity, mainLong.harmonicity);
    assert.deepEqual(poolLong.formants, mainLong.formants);
    assert.deepEqual(poolLong.cpps, mainLong.cpps);
    assert.deepEqual(poolLong.voiceReport, mainLong.voiceReport);
    assert.deepEqual(poolLong.mfcc, mainLong.mfcc);

    // 4) streamLongAudio yields chunks strictly in ascending index order despite parallel workers
    const streamedIndices = [];
    for await (const chunk of pool.streamLongAudio(longAudio, fs, {
      chunkDurationSeconds: 1.0,
      overlapDurationSeconds: 0.2,
      pitch: true,
      formants: false,
      intensity: false,
    })) {
      streamedIndices.push(chunk.chunkIndex);
    }
    assert.deepEqual(streamedIndices, [0, 1, 2, 3]);

    // 5) AbortSignal cleanly aborts mid-flight
    const ac = new AbortController();
    ac.abort();
    await assert.rejects(
      pool.analyzeLongAudio(longAudio, fs, {
        chunkDurationSeconds: 1.0,
        signal: ac.signal,
      }),
      { name: 'AbortError' },
    );
  } finally {
    await pool.terminate();
  }
});

test('linear-memory staging and zero-JSON flat exports match legacy *_json exports bit-for-bit', async () => {
  const engine = await enginePromise;
  const fs = 16000;
  // > 65,536 samples so multi-chunk staging loops (> 256 KB) are exercised for both f64 and f32.
  const vowelF64 = makeVowel(180, 230, fs, 5.0);
  assert.equal(vowelF64.length, 80000);
  const vowelF32 = Float32Array.from(vowelF64);
  const vowelArr = Array.from(vowelF64.subarray(0, 40000));

  // Verify staging writeSamples exact parity across Float64Array, Float32Array, and number[]
  engine.writeSamples(vowelF64);
  for (const idx of [0, 1, 32767, 32768, 65535, 65536, 79999]) {
    assert.equal(engine.exports.get_sample(idx), vowelF64[idx]);
  }
  engine.writeSamples(vowelF32);
  for (const idx of [0, 1, 65535, 65536, 79999]) {
    assert.equal(engine.exports.get_sample(idx), vowelF32[idx]);
  }
  engine.writeSamples(vowelArr);
  for (const idx of [0, 1, 32767, 32768, 39999]) {
    assert.equal(engine.exports.get_sample(idx), vowelArr[idx]);
  }

  // Construct a legacy engine with flat & staging exports stripped to compare against.
  const legacyExports = { ...engine.exports };
  delete legacyExports.memory;
  delete legacyExports.staging_init;
  delete legacyExports.staging_byte_len;
  delete legacyExports.copy_samples_f64_from_staging;
  delete legacyExports.copy_samples_f32_from_staging;
  delete legacyExports.copy_out_matrix_f64_to_staging;
  delete legacyExports.copy_out_samples_f64_to_staging;
  delete legacyExports.copy_out_i32_to_staging;
  delete legacyExports.analyze_intensity_flat_json;
  delete legacyExports.analyze_pitch_flat_json;
  delete legacyExports.analyze_pitch_filtered_ac_flat_json;
  delete legacyExports.analyze_formants_flat_json;
  delete legacyExports.analyze_harmonicity_flat_json;
  delete legacyExports.analyze_mfcc_flat_json;
  delete legacyExports.analyze_voice_report_flat_json;
  delete legacyExports.analyze_spectral_flat_json;
  const legacyEngine = new NganEngine(legacyExports);

  const clip = makeVowel(180, 220, fs, 1.0);
  const close = (a, b, tol = 1e-12) =>
    assert.ok(Math.abs(a - b) <= tol * Math.max(1, Math.abs(b)), `got ${a}, expected ${b}`);

  // Intensity
  const iFlat = engine.analyzeIntensity(clip, fs);
  const iLeg = legacyEngine.analyzeIntensity(clip, fs);
  assert.equal(iFlat.values.length, iLeg.values.length);
  for (let i = 0; i < iLeg.values.length; i++) close(iFlat.values[i], iLeg.values[i]);

  // Pitch (ac, cc, filtered_ac)
  for (const method of ['ac', 'cc', 'filtered_ac']) {
    const pFlat = engine.analyzePitch(clip, fs, { method });
    const pLeg = legacyEngine.analyzePitch(clip, fs, { method });
    assert.equal(pFlat.frames.length, pLeg.frames.length);
    for (let i = 0; i < pLeg.frames.length; i++) {
      close(pFlat.frames[i].time, pLeg.frames[i].time);
      close(pFlat.frames[i].strength, pLeg.frames[i].strength);
      if (pLeg.frames[i].frequency === null) {
        assert.equal(pFlat.frames[i].frequency, null);
      } else {
        close(pFlat.frames[i].frequency, pLeg.frames[i].frequency);
      }
    }
  }

  // Formants (raw & tracked)
  for (const track of [false, true]) {
    const fFlat = engine.analyzeFormants(clip, fs, { track });
    const fLeg = legacyEngine.analyzeFormants(clip, fs, { track });
    assert.equal(fFlat.frames.length, fLeg.frames.length);
    for (let i = 0; i < fLeg.frames.length; i++) {
      close(fFlat.frames[i].time, fLeg.frames[i].time);
      assert.equal(fFlat.frames[i].formants.length, fLeg.frames[i].formants.length);
      for (let j = 0; j < fLeg.frames[i].formants.length; j++) {
        close(fFlat.frames[i].formants[j].frequency, fLeg.frames[i].formants[j].frequency);
        close(fFlat.frames[i].formants[j].bandwidth, fLeg.frames[i].formants[j].bandwidth);
      }
    }
  }

  // Harmonicity (ac & cc)
  for (const method of ['ac', 'cc']) {
    const hFlat = engine.analyzeHarmonicity(clip, fs, { method });
    const hLeg = legacyEngine.analyzeHarmonicity(clip, fs, { method });
    assert.equal(hFlat.values.length, hLeg.values.length);
    for (let i = 0; i < hLeg.values.length; i++) {
      if (hLeg.values[i] === null) assert.equal(hFlat.values[i], null);
      else close(hFlat.values[i], hLeg.values[i]);
    }
  }

  // MFCC
  const mFlat = engine.analyzeMfcc(clip, fs, { numberOfCoefficients: 12 });
  const mLeg = legacyEngine.analyzeMfcc(clip, fs, { numberOfCoefficients: 12 });
  assert.equal(mFlat.frames.length, mLeg.frames.length);
  for (let i = 0; i < mLeg.frames.length; i++) {
    close(mFlat.frames[i].time, mLeg.frames[i].time);
    close(mFlat.frames[i].c0, mLeg.frames[i].c0);
    assert.equal(mFlat.frames[i].coeffs.length, mLeg.frames[i].coeffs.length);
    for (let j = 0; j < mLeg.frames[i].coeffs.length; j++) {
      close(mFlat.frames[i].coeffs[j], mLeg.frames[i].coeffs[j]);
    }
  }

  // VoiceReport
  const vFlat = engine.analyzeVoiceReport(clip, fs);
  const vLeg = legacyEngine.analyzeVoiceReport(clip, fs);
  assert.equal(vFlat.pulses.length, vLeg.pulses.length);
  for (let i = 0; i < vLeg.pulses.length; i++) close(vFlat.pulses[i], vLeg.pulses[i]);
  assert.deepEqual(vFlat.jitter, vLeg.jitter);
  assert.deepEqual(vFlat.shimmer, vLeg.shimmer);

  // Spectral (LTAS + CoG)
  const spFlat = engine.analyzeSpectral(clip, fs);
  const spLeg = legacyEngine.analyzeSpectral(clip, fs);
  assert.equal(spFlat.ltas.values.length, spLeg.ltas.values.length);
  for (let i = 0; i < spLeg.ltas.values.length; i++) close(spFlat.ltas.values[i], spLeg.ltas.values[i]);
  close(spFlat.centerOfGravityHz, spLeg.centerOfGravityHz);
  close(spFlat.centerOfGravityWeight, spLeg.centerOfGravityWeight);

  // Spectrogram / Mel / Bark / Cepstrogram return Float64Array
  const sg = engine.analyzeSpectrogram(clip, fs, { maxTimeColumns: 100 });
  assert.ok(sg.power instanceof Float64Array);
  const mel = engine.analyzeMelSpectrogram(clip, fs, { maxTimeColumns: 80 });
  assert.ok(mel.values instanceof Float64Array);
  const cpps = engine.analyzeCpps(clip, fs, { includeCepstrogram: true, maxTimeColumns: 80 });
  assert.ok(cpps.cepstrogram.power instanceof Float64Array);
});

test('tone, speaker range, unvoiced values and reusing the active pitch', async () => {
  const { normalizeF0, fiveLevel } = await import('../dist/index.js');
  assert.equal(normalizeF0(200, 100, 400), 0.5);
  assert.deepEqual([0, 50, 100, 200, 400, 600].map(f => fiveLevel(f, 100, 400)), [null, 1, 1, 3, 5, 5]);
  assert.equal(fiveLevel(100, 100, 100), 3);
  const engine = await createNgan();
  const silence = engine.analyzeTone(new Float32Array(8000), 16000, { count: 1 });
  assert.equal(silence.reference, null);
  assert.equal(silence.points[0].level, null);
  assert.equal(silence.points[0].frequency, null);
  const x = makeSine(200, 16000, 1);
  const result = engine.analyzeTone(x, 16000, { lowHz: 100, highHz: 400, count: 9 });
  assert.ok(result.points.every(p => p.level === 3 && Math.abs(p.normalized - 0.5) < 0.001));
  const part = engine.analyzeActiveTone(16000, { start: 0.2, end: 0.5, count: 5 });
  assert.equal(part.points.length, 5);
  assert.equal(part.points[0].time, 0.2);
  assert.equal(part.points.at(-1).time, 0.5);
  assert.equal(result.reference, part.reference);
  assert.throws(() => engine.analyzeActiveTone(16000, { lowHz: 250, highHz: 200 }), RangeError);
});

test('banded DTW agrees with an independent dense cost matrix', async () => {
  const engine = await createNgan();
  for (let n = 1; n <= 8; n++) for (let m = 1; m <= 9; m++) {
    const a = Array.from({ length: n }, (_, i) => (7 * i + n) % 5);
    const b = Array.from({ length: m }, (_, i) => (3 * i + m) % 7);
    for (const radius of [Math.abs(n - m), 10]) {
      const cost = Array.from({ length: n + 1 }, () => Array(m + 1).fill(Infinity));
      cost[0][0] = 0;
      for (let i = 1; i <= n; i++) for (let j = 1; j <= m; j++) {
        if (Math.abs(i - j) <= radius) cost[i][j] = Math.abs(a[i - 1] - b[j - 1]) +
          Math.min(cost[i - 1][j], cost[i][j - 1], cost[i - 1][j - 1]);
      }
      const result = engine.dtw(a, b, { radius });
      assert.equal(result.cost, cost[n][m]);
      assert.equal(result.distance, result.cost / result.path.length);
      assert.deepEqual(result.path[0], [0, 0]);
      assert.deepEqual(result.path.at(-1), [n - 1, m - 1]);
      assert.ok(result.path.every(([i, j]) => Math.abs(i - j) <= radius));
      assert.equal(result.path.reduce((sum, [i, j]) => sum + Math.abs(a[i] - b[j]), 0), result.cost);
    }
  }
  assert.equal(engine.dtw([0, 0], [3, 4], { dimensions: 2 }).cost, 5);
  assert.throws(() => engine.dtw([1], [1, 2], { radius: 0 }), RangeError);
  assert.throws(() => engine.dtw([1], [NaN]), RangeError);
  assert.throws(() => engine.dtw([1, 2], [1, 2], { maxCells: 3 }), RangeError);
  assert.throws(() => engine.dtw([1], [1], { dimensions: 2 }), RangeError);
});

test('batch TextGrid rows survive bad files and preserve order across workers', async t => {
  const engine = await createNgan();
  const pool = await createNganWorkerPool({ poolSize: 2 });
  t.after(() => pool.terminate());
  const samples = new Float64Array(16000);
  samples.set(makeSine(180, 16000, 0.4), 4000);
  const label = '元音 "a"';
  const { textGrid } = engine.detectSilences(samples, 16000, { silentLabel: '', soundingLabel: label });
  const item = { samples, sampleRate: 16000, textGrid };
  const inputs = [
    { ...item, id: 'A' },
    { ...item, id: 'bad', textGrid: 'invalid' },
    { ...item, id: 'B', options: { skipEmpty: false } },
  ];
  const options = { tierName: 'silences', trajectoryPoints: [0, 0.25, 0.75, 1], energyIntensity: false };
  const result = engine.analyzeTextGridBatch(inputs, options);
  assert.deepEqual(await pool.analyzeTextGridBatch(inputs, options), result);
  assert.deepEqual(result.map(r => r.id), ['A', 'bad', 'B']);
  assert.match(result[1].error, /TextGrid/);
  assert.equal(result[0].segments.length, 1);
  assert.equal(result[0].segments[0].label, label);
  assert.deepEqual(result[0].segments[0].trajectory.map(p => p.proportion), options.trajectoryPoints);
  assert.equal(result[2].segments.length, 3);
  assert.throws(() => engine.detectSilences(samples, 16000, { thresholdDb: 0 }), RangeError);
  assert.throws(() => engine.analyzeLpc(samples, 16000, { order: 800 }), RangeError);
  assert.throws(() => engine.analyzeFormantPath(samples, 8000), RangeError);
});

test('change gender controls pitch and duration independently of formant shift', async () => {
  const engine = await createNgan();
  const x = makeSine(170, 16000, 0.5);
  for (const ratio of [0.85, 1.2]) {
    const y = engine.changeGender(x, 16000, {
      formantShiftRatio: ratio, durationFactor: 1.25, pitchRangeFactor: 0, pitchMedian: 215,
    });
    assert.equal(y.length, 10000);
    assert.ok(y.every(Number.isFinite));
    assert.ok(Math.abs(engine.analyzeTone(y, 16000).reference - 215) < 2);
  }
  assert.throws(() => engine.changeGender(x, 16000, { pitchRangeFactor: -1 }), RangeError);
  assert.throws(() => engine.changeGender(x, 16000, { pitchFloor: 500, pitchCeiling: 200 }), RangeError);
});

test('DTW staging spans multiple pages and leaves the cached recording intact', async () => {
  const engine = await createNgan();
  const expected = engine.analyzeTone(makeSine(195, 16000, 0.4), 16000, { count: 5 });
  const a = new Float64Array(33001);
  const b = new Float32Array(a.length);
  b[33000] = 0.5;
  assert.equal(engine.dtw(a, b, { radius: 0 }).cost, 0.5);
  assert.deepEqual(engine.analyzeActiveTone(16000, { count: 5 }), expected);
});

test('large downward pitch edit and frequency scaling of an upper partial', async () => {
  const engine = await createNgan();
  const lowered = engine.changeGender(makeSine(300, 16000, 1), 16000, {
    formantShiftRatio: 1.2, pitchMedian: 100, pitchRangeFactor: 0,
  });
  assert.ok(Math.abs(engine.analyzeTone(lowered, 16000).reference - 100) < 1);
  // A 3000 Hz tone has no voiced pulses below 600 Hz, so Praat's randomized
  // 8–12 ms unvoiced OLA broadens the line around 3600 Hz while keeping its
  // spectral centroid at 3600 Hz.
  const upper = engine.changeGender(makeSine(3000, 16000, 1), 16000, { formantShiftRatio: 1.2 });
  const { centerOfGravityHz } = engine.analyzeSpectral(upper, 16000);
  assert.ok(Math.abs(centerOfGravityHz - 3600) < 2, `CoG=${centerOfGravityHz}`);
  const { real, imaginary, df } = engine.analyzeSpectrum(upper, 16000);
  const magnitudes = real.map((v, i) => Math.hypot(v, imaginary[i]));
  const peak = magnitudes.indexOf(Math.max(...magnitudes)) * df;
  assert.ok(Math.abs(peak - 3600) < 60, `peak=${peak}`);
});

test('FormantPath zero transition penalties select the best local quality', async () => {
  const engine = await createNgan();
  const samples = makeSine(180, 16000, 0.25);
  for (let i = 0; i < samples.length; i++) samples[i] += 0.05 * Math.sin(i * i);
  const result = engine.analyzeFormantPath(samples, 16000, {
    steps: 2, frequencyWeight: 0, ceilingWeight: 0,
    stressWeight: 0, intensityStepDb: 0, pathMode: 'minimum',
  });
  for (const [j, selected] of result.path.entries()) {
    const q = result.candidates.map(tier => {
      const formants = tier.frames[j].formants.slice(0, 4);
      return Math.min(20, formants.reduce((s, f) => s + f.frequency / f.bandwidth, 0) / formants.length);
    });
    assert.ok(Math.max(...q) - q[selected] < 1e-7);
    assert.deepEqual(result.selected.frames[j], result.candidates[selected].frames[j]);
  }
});

test('FormantPath handles silence, disabled terms and invalid fits', async () => {
  const engine = await createNgan();
  const x = new Float64Array(4000);
  const path = engine.analyzeFormantPath(x, 16000, { steps: 1 });
  assert.ok(path.stress.flat().every(v => v === null));
  assert.ok(path.intensityWeights.flat().every(v => v === 1));
  const tone = makeSine(200, 16000, 0.3);
  const off = engine.analyzeFormantPath(tone, 16000, { stressWeight: 0, intensityStepDb: 0, steps: 0 });
  assert.ok(off.stress[0].every(v => v === null));
  assert.ok(off.intensityWeights[0].every(v => v === 1));
  for (const options of [{ coefficients: [] }, { coefficients: [2.5] }, { coefficients: [8] },
    { stressPower: 0 }, { intensityStepDb: -1 }, { stressWeight: 1.01 }]) {
    assert.throws(() => engine.analyzeFormantPath(x, 16000, options), RangeError);
  }
});

test('speech activity rejects steady background, handles silence and exports custom labels', async () => {
  const engine = await createNgan();
  const x = new Float64Array(16000);
  let seed = 1234;
  for (let i = 0; i < x.length; i++) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    x[i] = 0.01 * (seed / 2147483648 - 1);
  }
  assert.equal(engine.detectSilences(x, 16000).intervals[0].text, 'sounding');
  const result = engine.detectSpeechActivity(x, 16000, { silentLabel: '背景', soundingLabel: '话音' });
  assert.deepEqual(result.intervals, [{ xmin: 0, xmax: 1, text: '背景' }]);
  const rows = engine.analyzeTextGridSegments(x, 16000, result.textGrid, { tierName: 'union' });
  assert.equal(rows[0].label, '背景');
  for (const n of [1, 160, 8000]) {
    const { intervals } = engine.detectSpeechActivity(new Float32Array(n), 16000);
    assert.deepEqual(intervals, [{ xmin: 0, xmax: n / 16000, text: 'non-speech' }]);
  }
  assert.throws(() => engine.detectSpeechActivity(x, 16000, { minFrequency: 7000 }), RangeError);
});

test('Change gender returns an exact sample count after fractional rate conversion', async () => {
  const engine = await createNgan();
  const x = makeSine(235, 44100, 0.307);
  for (const ratio of [0.77, 1, 1.237]) {
    const options = { formantShiftRatio: ratio, durationFactor: 1.071 };
    const y = engine.changeGender(x, 44100, options);
    assert.equal(y.length, Math.round(x.length * options.durationFactor));
    assert.ok(y.every(Number.isFinite));
    assert.deepEqual(y, engine.changeGender(x, 44100, options));
  }
});

test('Change gender supports deterministic MT19937-64 seeds and suppresses 100 Hz unvoiced buzz', async () => {
  const engine = await createNgan();
  const fs = 16000;
  let state = 999;
  const noise = Float64Array.from({ length: fs }, () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return (state / 2147483648 - 1) * 0.2;
  });
  const defOut = engine.changeGender(noise, fs, { formantShiftRatio: 1, durationFactor: 1.5 });
  const seededDefault = engine.changeGender(noise, fs, { formantShiftRatio: 1, durationFactor: 1.5, seed: 5489 });
  const altSeed = engine.changeGender(noise, fs, { formantShiftRatio: 1, durationFactor: 1.5, seed: 123456 });
  assert.deepEqual(defOut, seededDefault);
  let maxDiff = 0;
  for (let i = 0; i < defOut.length; i++) maxDiff = Math.max(maxDiff, Math.abs(defOut[i] - altSeed[i]));
  assert.ok(maxDiff > 0.01, `expected different unvoiced hops for distinct seeds, maxDiff=${maxDiff}`);
  let c100 = 0, s100 = 0, dc = 0;
  for (let i = 1600; i < defOut.length - 1600; i++) {
    const p = defOut[i] * defOut[i];
    const ang = (2 * Math.PI * 100 * i) / fs;
    c100 += p * Math.cos(ang);
    s100 += p * Math.sin(ang);
    dc += p;
  }
  assert.ok((2 * Math.hypot(c100, s100)) / dc < 0.1);
  for (const seed of [-1, 1.5, Number.NaN, Number.MAX_SAFE_INTEGER + 2]) {
    assert.throws(() => engine.changeGender(noise, fs, { seed }), RangeError);
  }
});

test('adaptive speech activity rejects varying noise, preserves quiet speech and detects fricative edges', async () => {
  const engine = await createNgan();
  const fs = 16000;
  const rng = seed => {
    let s = seed >>> 0;
    return () => {
      s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
      return s / 2147483648 - 1;
    };
  };
  const white = (n, seed) => {
    const r = rng(seed);
    return Float64Array.from({ length: n }, () => r());
  };
  const pink = (n, seed) => {
    const r = rng(seed);
    const out = new Float64Array(n);
    let b0 = 0, b1 = 0, b2 = 0;
    for (let i = 0; i < n; i++) {
      const w = r();
      b0 = 0.997 * b0 + w * 0.029;
      b1 = 0.985 * b1 + w * 0.032;
      b2 = 0.950 * b2 + w * 0.048;
      out[i] = (b0 + b1 + b2 + w * 0.018) * 3;
    }
    return out;
  };
  const norm = (x, rmsTarget) => {
    const rms = Math.sqrt(x.reduce((s, v) => s + v * v, 0) / x.length);
    return x.map(v => (v * rmsTarget) / rms);
  };

  // 1. Amplitude-modulated white noise (20 dB swings): praat flags speech, adaptive rejects.
  const modWhite = white(2 * fs, 4).map(
    (v, i) => v * 0.05 * (0.1 + 0.9 * (0.5 + 0.5 * Math.sin((2 * Math.PI * 2 * i) / fs))),
  );
  assert.ok(engine.detectSpeechActivity(modWhite, fs).intervals.some(iv => iv.text === 'speech'));
  assert.deepEqual(engine.detectSpeechActivity(modWhite, fs, { mode: 'adaptive' }).intervals, [
    { xmin: 0, xmax: 2, text: 'non-speech' },
  ]);

  // 2. Switching pink <-> white noise every 0.35 s: adaptive rejects all non-speech.
  const pN = pink(33600, 5), wN = white(33600, 6);
  const switching = Float64Array.from(
    { length: 33600 },
    (_, i) => 0.05 * (Math.floor(i / 5600) % 2 === 0 ? pN[i] : wN[i]),
  );
  assert.deepEqual(engine.detectSpeechActivity(switching, fs, { mode: 'adaptive' }).intervals, [
    { xmin: 0, xmax: 33600 / fs, text: 'non-speech' },
  ]);

  // 3. Broadband impulsive knocks on ambient noise: adaptive rejects all non-speech.
  const knocks = white(2 * fs, 8).map(v => v * 0.01);
  for (const pos of [4800, 14400, 24000]) {
    const burst = white(400, pos);
    for (let k = 0; k < 400; k++) knocks[pos + k] += burst[k] * 0.6 * Math.exp(-k / 100);
  }
  assert.deepEqual(engine.detectSpeechActivity(knocks, fs, { mode: 'adaptive' }).intervals, [
    { xmin: 0, xmax: 2, text: 'non-speech' },
  ]);

  // 4. Two vowels [0.5-1.1] and [1.8-2.4] in amplitude-modulated white noise.
  const m3 = white(3 * fs, 9).map(
    (v, i) => v * 0.06 * (0.15 + 0.85 * (0.5 + 0.5 * Math.sin((2 * Math.PI * 1.7 * i) / fs))),
  );
  const v1 = norm(makeVowel(175, 190, fs, 0.6), 0.16);
  const v2 = norm(makeVowel(210, 230, fs, 0.6), 0.16);
  for (let i = 0; i < v1.length; i++) {
    m3[8000 + i] += v1[i];
    m3[28800 + i] += v2[i];
  }
  const twoSpeech = engine.detectSpeechActivity(m3, fs, { mode: 'adaptive' }).intervals
    .filter(iv => iv.text === 'speech');
  assert.equal(twoSpeech.length, 2);
  assert.ok(Math.abs(twoSpeech[0].xmin - 0.5) < 0.06 && Math.abs(twoSpeech[0].xmax - 1.1) < 0.06);
  assert.ok(Math.abs(twoSpeech[1].xmin - 1.8) < 0.06 && Math.abs(twoSpeech[1].xmax - 2.4) < 0.06);

  // 5. Quiet speech [0.4-1.0] + loud broadband door slam at [1.60]: keeps speech, rejects slam.
  const quietBang = white(2 * fs, 12).map(v => v * 0.002);
  const qv = norm(makeVowel(185, 200, fs, 0.6), 0.04);
  for (let i = 0; i < qv.length; i++) quietBang[6400 + i] += qv[i];
  const slam = white(640, 99);
  for (let k = 0; k < 640; k++) quietBang[25600 + k] += slam[k] * 0.9 * Math.exp(-k / 150);
  const qbSpeech = engine.detectSpeechActivity(quietBang, fs, { mode: 'adaptive' }).intervals
    .filter(iv => iv.text === 'speech');
  assert.equal(qbSpeech.length, 1);
  assert.ok(Math.abs(qbSpeech[0].xmin - 0.4) < 0.06 && Math.abs(qbSpeech[0].xmax - 1.0) < 0.06);

  // 6. Sustained 1.5 s vowel [0.3-1.8]: no mid-vowel dropout.
  const sustained = new Float64Array(33600);
  sustained.set(norm(makeVowel(165, 165, fs, 1.5), 0.2), 4800);
  const sustSpeech = engine.detectSpeechActivity(sustained, fs, { mode: 'adaptive' }).intervals
    .filter(iv => iv.text === 'speech');
  assert.equal(sustSpeech.length, 1);
  assert.ok(Math.abs(sustSpeech[0].xmin - 0.3) < 0.06 && Math.abs(sustSpeech[0].xmax - 1.8) < 0.06);

  // 7. Leading/trailing unvoiced /s/ fricatives around a vowel in modulated pink noise.
  const mp = pink(2 * fs, 13).map(
    (v, i) => v * 0.025 * (0.2 + 0.8 * (0.5 + 0.5 * Math.sin((2 * Math.PI * 1.3 * i) / fs))),
  );
  const sW = white(2400, 14);
  const fric = new Float64Array(2400);
  for (let i = 2; i < 2400; i++) fric[i] = 0.09 * (sW[i] - 1.5 * sW[i - 1] + 0.6 * sW[i - 2]);
  const midV = norm(makeVowel(185, 195, fs, 0.5), 0.16);
  for (let i = 0; i < 2400; i++) {
    mp[8000 + i] += fric[i];
    mp[18400 + i] += fric[i];
  }
  for (let i = 0; i < midV.length; i++) mp[10400 + i] += midV[i];
  const fricSpeech = engine.detectSpeechActivity(mp, fs, { mode: 'adaptive' }).intervals
    .filter(iv => iv.text === 'speech');
  assert.equal(fricSpeech.length, 1);
  assert.ok(Math.abs(fricSpeech[0].xmin - 0.5) < 0.06 && Math.abs(fricSpeech[0].xmax - 1.3) < 0.06);

  // Validation.
  assert.throws(() => engine.detectSpeechActivity(modWhite, fs, { mode: 'unknown' }), RangeError);
});
