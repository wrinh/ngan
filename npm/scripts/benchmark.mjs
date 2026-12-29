// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Run against the built SDK, including input upload and result readout.
// Optionally pass a previous build's dist/index.js to compare on one CPU.
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { createNgan } from '../dist/index.js';

const fs = 16000;
const samples = Float64Array.from({ length: 5 * fs }, (_, i) => {
  const f = i < 2 * fs ? 170 : 235;
  return 0.34 * Math.sin(2 * Math.PI * i * f / fs)
    + 0.14 * Math.sin(4 * Math.PI * i * f / fs)
    + 0.01 * Math.sin(91.63 * i * i);
});
const engines = [await createNgan()];
if (process.argv[2]) {
  const baseline = await import(pathToFileURL(resolve(process.argv[2])).href);
  engines.push(await baseline.createNgan());
}

const jobs = [
  ['Burg', engine => engine.analyzeFormants(samples, fs)],
  ['MFCC', engine => engine.analyzeMfcc(samples, fs)],
  ['Bark', engine => engine.analyzeBarkSpectrogram(samples, fs)],
  ['Voice Report', engine => engine.analyzeVoiceReport(samples, fs)],
  ['CPPS default', engine => engine.analyzeCpps(samples, fs)],
  ['CPPS least squares', engine => engine.analyzeCpps(samples, fs, { fitMethod: 'least_squares' })],
];
console.log(`Node ${process.version}, ${process.platform}/${process.arch}, 5 s mono, 16 kHz, warm medians in ms`);
const results = [];
for (const [name, run] of jobs) {
  // Older SDKs silently ignore fitMethod. Don't compare different fits as OLS.
  const available = name === 'CPPS least squares'
    ? engines.filter(e => typeof e.exports.analyze_cepstrogram_cpps_v2_meta_json === 'function')
    : engines;
  const rounds = name.startsWith('CPPS') ? 5 : 13;
  const times = available.map(() => []);
  for (let round = -1; round < rounds; round++) {
    // Alternate the order so CPU frequency changes affect both builds.
    for (let j = 0; j < available.length; j++) {
      const i = (j + round + available.length) % available.length;
      const start = performance.now();
      run(available[i]);
      const elapsed = performance.now() - start;
      if (round >= 0) times[i].push(elapsed);
    }
  }
  const [current, previous] = times.map(t => t.sort((a, b) => a - b)[rounds >> 1]);
  const row = { analysis: name, rounds, current: current.toFixed(2) };
  if (previous !== undefined) {
    row.previous = previous.toFixed(2);
    row.change = ((current / previous - 1) * 100).toFixed(1) + '%';
  }
  results.push(row);
}
console.table(results);
