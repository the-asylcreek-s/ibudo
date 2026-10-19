import { rolldown } from 'rolldown';
import { bundledLanguagesInfo } from 'shiki/langs';
import theme from 'shiki/themes/gruvbox-dark-hard.mjs';
import { mkdir, writeFile, copyFile, readFile, readdir, rm } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = resolve(import.meta.dirname, '../IbudoWebAssets/NativeSyntax');
await rm(`${out}/languages`, { recursive: true, force: true });
await mkdir(`${out}/languages`, { recursive: true });
const bundle = await rolldown({ input: resolve(import.meta.dirname, 'engine.mjs'), onwarn(warning) { throw new Error(warning.message); } });
await bundle.write({ file: `${out}/engine.js`, format: 'iife', name: 'IbudoSyntax', minify: true });
await bundle.close();
const entries = {};
const registrations = new Map();
for (const info of bundledLanguagesInfo) {
  const grammars = (await info.import()).default;
  // Shiki's modules include the transitive embedded grammar closure.
  const entry = { canonical: info.id, grammars: grammars.map(grammar => grammar.name) };
  for (const grammar of grammars) {
    const content = JSON.stringify(grammar);
    if (registrations.has(grammar.name) && registrations.get(grammar.name) !== content)
      throw new Error(`Conflicting grammar registration: ${grammar.name}`);
    if (!/^[a-z0-9_-]+$/i.test(grammar.name)) throw new Error('Invalid grammar filename');
    registrations.set(grammar.name, content);
    if (grammar.name === info.id) for (const extension of grammar.fileTypes ?? []) entries[extension.toLowerCase()] ??= entry;
  }
  for (const name of [info.id, ...(info.aliases ?? [])]) entries[name.toLowerCase()] = entry;
}
for (const [name, content] of registrations) await writeFile(`${out}/languages/${name}.json`, content);
await writeFile(`${out}/languages.json`, JSON.stringify(entries));
await writeFile(`${out}/theme.json`, JSON.stringify(theme));
await copyFile(fileURLToPath(import.meta.resolve('shiki/onig.wasm')), `${out}/onig.wasm`);
const licenses = [];
const pnpm = resolve(import.meta.dirname, 'node_modules/.pnpm');
for (const entry of (await readdir(pnpm)).sort()) {
  if (!entry.includes('@')) continue;
  const packageName = entry.split('@').filter(Boolean)[0].replace('+', '/');
  const name = entry.startsWith('@') ? `@${packageName}` : packageName;
  const directory = `${pnpm}/${entry}/node_modules/${name}`;
  let files;
  try { files = await readdir(directory); } catch { continue; }
  for (const file of files.filter(name => /^(licen[cs]e|copying|notice)(\.|$)/i.test(name))) {
    licenses.push(`===== ${entry}/${file} =====\n${await readFile(`${directory}/${file}`, 'utf8')}`);
  }
}
licenses.push(`===== Oniguruma (WASM engine) =====\n${await readFile(new URL('ONIGURUMA-LICENSE.txt', import.meta.url), 'utf8')}`);
await writeFile(`${out}/THIRD-PARTY-NOTICES.txt`, licenses.join('\n\n'));
console.log(`Bundled ${bundledLanguagesInfo.length} languages with aliases and dependency closures.`);
