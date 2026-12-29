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
