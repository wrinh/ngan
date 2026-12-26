// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Golden values come only from scripts/generate-praat-reference.py.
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
