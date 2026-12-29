// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Golden values come from generate-praat-reference.py and praat7.praat.
// Keep tolerances here in physical units, separate from the generated files.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { createNgan } from '../dist/index.js';

const fixture = name => readFileSync(new URL('./fixtures/' + name, import.meta.url));
const ref = JSON.parse(fixture('praat.json'));
const fs = ref.sampleRate;
const engine = await createNgan();

function pcm(name) {
  const bytes = fixture(name + '.s16le');
  return Float64Array.from({ length: bytes.length / 2 }, (_, i) => bytes.readInt16LE(i * 2) / 32768);
}
const glide = pcm('glide');
const ref7 = JSON.parse(fixture('praat7.json'));

function close(label, value, expected, tolerance) {
  if (expected === null) return assert.equal(value, null, label);
  assert.ok(Number.isFinite(value) && Math.abs(value - expected) <= tolerance,
    `${label} measured ${value}, Praat ${expected} ± ${tolerance}`);
}

function grid(tier, reference, length) {
  assert.equal(length, reference.frames);
  close('first frame (s)', tier.t1, reference.t1, 1e-12);
  close('frame step (s)', tier.dt, reference.dt, 1e-12);
}

for (const method of ['ac', 'cc']) {
  test(`Praat ${ref.praat} pitch and voicing (${method}) across a pause`, () => {
    const result = engine.analyzePitch(glide, fs, { method });
    const pitch = ref['pitch_' + method];
    grid(result, pitch, result.frames.length);
    for (const [i, frame] of result.frames.entries()) {
      close(`F0[${i}] Hz`, frame.frequency, pitch.values[i], 0.001);
    }
  });

  test(`Praat ${ref.praat} harmonicity (${method})`, () => {
    const hnr = ref['hnr_' + method];
    const result = engine.analyzeHarmonicity(glide, fs, { method });
    grid(result, hnr, result.values.length);
    // CC frame 39 peaks near the end of the lag range. Dropping the final
    // sample from the sinc interpolation changes its HNR by 0.85 dB.
    for (const [i, value] of result.values.entries()) {
      close(`HNR[${i}] dB`, value, hnr.values[i], method === 'cc' ? 1e-5 : 0.002);
    }
  });
}

test(`Praat ${ref.praat} intensity and silence floor`, () => {
  const result = engine.analyzeIntensity(glide, fs);
  grid(result, ref.intensity, result.values.length);
  for (const [i, db] of result.values.entries()) {
    const expected = ref.intensity.values[i];
    close(`SPL[${i}] dB`, db, expected, expected === -300 ? 0 : 0.08);
  }
});

test(`Praat ${ref.praat} Burg frequency and bandwidth without resampling`, () => {
  const result = engine.analyzeFormants(pcm('resonance'), fs, {
    maxNumFormants: 1, maxFormantFreq: fs / 2,
  });
  grid(result, ref.burg, result.frames.length);
  for (const [i, frame] of result.frames.entries()) {
    assert.equal(frame.formants.length, 1);
    close(`F1[${i}] Hz`, frame.formants[0].frequency, ref.burg.values[i][0], 0.001);
    close(`B1[${i}] Hz`, frame.formants[0].bandwidth, ref.burg.values[i][1], 0.001);
  }
});

test(`Praat ${ref.praat} spectrogram and spectral centroid`, () => {
  const sg = engine.analyzeSpectrogram(glide, fs);
  grid(sg, ref.spectrogram, sg.numberOfTimeFrames);
  assert.equal(sg.numberOfFrequencyBands, ref.spectrogram.bands);
  close('first band (Hz)', sg.f1, ref.spectrogram.f1, 1e-10);
  close('band step (Hz)', sg.df, ref.spectrogram.df, 1e-10);
  for (const [band, i, expected] of ref.spectrogram.bins) {
    close(`PSD[${band},${i}]`, sg.power[band * sg.numberOfTimeFrames + i], expected, 1e-10);
  }
  close('CoG (Hz)', engine.analyzeSpectral(glide, fs).centerOfGravityHz, ref.centroid, 0.01);
});

for (const sound of ref7.sounds) {
  const samples = pcm(sound.name);
  const label = `Praat ${ref7.praat} ${sound.name}`;
  test(label + ' all default resampled Burg frequencies and bandwidths', () => {
    const { frames } = engine.analyzeFormants(samples, fs);
    assert.equal(frames.length, sound.formants.length);
    for (const [i, frame] of frames.entries()) {
      const [time, ...row] = sound.formants[i];
      close(`time[${i}] s`, frame.time, time, 1e-12);
      assert.equal(frame.formants.length * 2, row.length);
      for (let j = 0; j < row.length / 2; j++) {
        close(`F${j+1}[${i}] Hz`, frame.formants[j].frequency, row[2*j], 0.01);
        close(`B${j+1}[${i}] Hz`, frame.formants[j].bandwidth, row[2*j+1], 0.05);
      }
    }
  });

  test(label + ' MFCC including c0 and every DCT coefficient', () => {
    const { frames } = engine.analyzeMfcc(samples, fs);
    assert.equal(frames.length, sound.mfcc.length);
    for (const [i, frame] of frames.entries()) {
      const values = [frame.c0, ...frame.coeffs];
      assert.equal(values.length, sound.mfcc[i].length);
      values.forEach((v, j) => close(`c${j}[${i}]`, v, sound.mfcc[i][j], 1e-7));
    }
  });

  test(label + ' CPPS smoothing, tilt subtraction and regression methods', () => {
    // The short Theil-Sen interval keeps native Praat on its exhaustive
    // selection path, avoiding random subsampling in the reference run.
    const cases = {
      theilShort: { tiltLineQuefrencyMax: 0.002 },
      siegel: { fitMethod: 'robust', tiltLineQuefrencyMax: 0.021 },
      tilted: { fitMethod: 'least_squares' },
      leastSquares: { fitMethod: 'least_squares', lineType: 'straight',
        subtractTiltBeforeSmoothing: false, timeAveragingWindow: 0.01,
        quefrencyAveragingWindow: 0.001 },
    };
    for (const [key, options] of Object.entries(cases)) {
      close(key + ' dB', engine.analyzeCpps(samples, fs, options).cppsDb, sound[key], 1e-5);
    }
  });

  if (sound.shimmer) test(label + ' pulse tracking and all six shimmer measures', () => {
    const { pulses, shimmer } = engine.analyzeVoiceReport(samples, fs);
    assert.equal(pulses.length, sound.pulses);
    for (const [i, key] of ['localRel', 'localDb', 'apq3', 'apq5', 'apq11', 'dda'].entries()) {
      close(key, shimmer[key], sound.shimmer[i], 1e-9);
    }
  });
}

const extended = JSON.parse(fixture('praat7-features.json'));

test('Praat 7 Burg LPC gain and all 16 coefficients at five checkpoints', () => {
  const lpc = engine.analyzeLpc(glide, fs);
  assert.equal(lpc.frames.length, extended.frames);
  for (const [i, gain, ...a] of extended.lpc) {
    const frame = lpc.frames[i - 1];
    close('gain', frame.gain, gain, 1e-10);
    assert.equal(frame.coefficients.length, a.length);
    a.forEach((value, j) => close('a' + (j + 1), frame.coefficients[j], value, 1e-9));
  }
});

test('Praat 7 complex spectrum and signed cepstrum include DC and Nyquist', () => {
  const spectrum = engine.analyzeSpectrum(glide, fs);
  const cepstrum = engine.analyzeCepstrum(glide, fs);
  assert.equal(spectrum.df, fs / glide.length);
  assert.equal(cepstrum.dq, 1 / fs);
  for (const [i, re, im] of extended.spectrum) {
    close('real', spectrum.real[i - 1], re, 1e-12);
    close('imaginary', spectrum.imaginary[i - 1], im, 1e-12);
  }
  for (const [i, value] of extended.cepstrum) {
    close('cepstrum', cepstrum.values[i - 1], value, 1e-6);
  }
});

test('Praat 7 FormantPath middle selection and F/B across all nine ceilings', () => {
  const result = engine.analyzeFormantPath(glide, fs, { findPath: false });
  assert.equal(result.path.length, extended.frames);
  assert.ok(result.path.every(i => i === 4));
  assert.equal(result.candidates.length, 9);
  for (const [i, time, frequency, bandwidth] of extended.middle) {
    const frame = result.selected.frames[i - 1];
    close('frame time', frame.time, time, 1e-12);
    close('F1', frame.formants[0].frequency, frequency, 1e-5);
    close('B1', frame.formants[0].bandwidth, bandwidth, 1e-5);
  }
  for (const [i, ...values] of extended.quality) {
    values.forEach((value, k) => {
      const peaks = result.candidates[k].frames[i - 1].formants.slice(0, 4);
      const q = peaks.reduce((s, f) => s + f.frequency / f.bandwidth, 0) / peaks.length;
      close('candidate ' + k + ' mean F/B', q, value, 1e-6);
    });
  }
});

test('Praat 7 To TextGrid (silences) on the padded glide', () => {
  const padded = new Float64Array(fs);
  padded.set(glide, 4000);
  const { intervals } = engine.detectSilences(padded, fs);
  assert.deepEqual(intervals.map(i => i.text), ['silent', 'sounding', 'silent']);
  close('onset', intervals[1].xmin, extended.sounding[0], 1e-12);
  close('offset', intervals[1].xmax, extended.sounding[1], 1e-12);
});

test('Praat 7 path finder, asymmetric window edges, gaps and per-track Legendre orders', () => {
  const path = engine.analyzeFormantPath(glide, fs);
  for (const [oneBased, ...values] of extended.stress) {
    for (const [s, value] of values.entries()) {
      // The low-energy pause amplifies tiny differences in the reconstructed poles.
      const tol = oneBased === 47 ? 2e-5 * Math.max(1, value) : 1e-6;
      close('stress ' + s + '/' + oneBased, path.stress[s][oneBased - 1], value, tol);
    }
  }
  assert.equal(path.path.length, extended.selected.length);
  for (const [i, f] of extended.selected.entries()) {
    close('selected F1 (Hz) at ' + i, path.selected.frames[i].formants[0].frequency, f, 1e-4);
  }
  // A wide sigmoid changes the decision on 11 frames of this signal.
  const wide = engine.analyzeFormantPath(glide, fs, { intensityStepDb: 150 });
  assert.equal(wide.path.filter((s, i) => s !== path.path[i]).length, 11);
  extended.wideModulation.forEach((hz, i) =>
    close('wide modulation F1 (Hz)', wide.selected.frames[i].formants[0].frequency, hz, 1e-4));
  const custom = engine.analyzeFormantPath(glide, fs, {
    coefficients: [2, 3, 4], stressWindow: 0.045, stressPower: 1.5,
  });
  close('custom stress', custom.stress[2][32], extended.custom, 1e-6);
  assert.ok(Math.min(...path.intensityWeights.flat()) < 0.01);
  assert.ok(Math.max(...path.intensityWeights.flat()) > 0.99);
});

test('Praat 7 speech activity, silence and combined tiers', () => {
  const padded = new Float64Array(fs);
  padded.set(glide, 4000);
  const result = engine.detectSpeechActivity(padded, fs);
  assert.deepEqual(result.tiers.map(t => t.name), ['union', 'silences', 'VAD']);
  for (const [j, refTier] of extended.vad.entries()) {
    const tier = result.tiers[j].intervals;
    assert.equal(tier.length, refTier.length);
    for (const [i, [label, end]] of refTier.entries()) {
      assert.equal(tier[i].text, label);
      close('start', tier[i].xmin, i ? refTier[i - 1][1] : 0, 1e-12);
      close('end', tier[i].xmax, end, 1e-12);
    }
  }
  const raw = engine.detectSpeechActivity(padded, fs, { thresholdDb: -50 });
  assert.deepEqual(raw.tiers, result.tiers.slice(-1));
});

test('Praat 7 Change gender output size, voiced RMS and median in both directions', () => {
  for (const [formantShiftRatio, n, rms, median] of extended.gender) {
    const y = engine.changeGender(glide, fs, {
      formantShiftRatio, pitchMedian: 200, pitchRangeFactor: 0, durationFactor: 1.25,
    });
    assert.equal(y.length, n);
    const voiced = y.subarray(960, 3040);
    close('RMS (Pa)', Math.sqrt(voiced.reduce((s, v) => s + v*v, 0) / voiced.length), rms, 1e-6);
    const f = engine.analyzePitch(y, fs).frames.filter(p => p.time >= 0.06 && p.time <= 0.19)
      .map(p => p.frequency).sort((a, b) => a - b);
    close('median Hz', (f[(f.length - 1) >> 1] + f[f.length >> 1]) / 2, median, 0.01);
  }
});
