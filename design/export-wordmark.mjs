// Writes the outlines that the About window draws, Ibudo/About/wordmark.json, from letters.js.
// Run it with node after changing the letters. Ibudo/About/Wordmark.swift animates them.
import { readFileSync, writeFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const read = name => readFileSync(new URL(name, import.meta.url), 'utf8');
const pieces = runInNewContext(`${read('glyphs.js')}\n${read('letters.js')}\nPIECES`, { document: {} });
// The outlines are sampled far more finely than the window needs. Keep every point of the short strokes.
const thin = points => points.filter((_, i) => points.length < 200 || i % 4 === 0).map(p => p.map(Math.round));
const out = Object.fromEntries(Object.entries(pieces).map(([name, points]) => [name, thin(points)]));
writeFileSync(new URL('../Ibudo/About/wordmark.json', import.meta.url), JSON.stringify(out) + '\n');
