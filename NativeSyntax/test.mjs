import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
const root = new URL('../IbudoWebAssets/NativeSyntax/', import.meta.url);
const read = path => readFile(new URL(path, root));
const json = async path => JSON.parse(await read(path));
const context = vm.createContext({ WebAssembly, Uint8Array });
vm.runInContext(String(await read('engine.js')), context);
await context.IbudoSyntax.initialize([...await read('onig.wasm')], await json('theme.json'));
const languages = await json('languages.json');
test('every offline language resolves with its embedded dependencies', async () => {
  for (const entry of new Map(Object.values(languages).map(entry => [entry.canonical, entry])).values()) {
    const language = entry.canonical;
    const grammars = await Promise.all(entry.grammars.map(name => json(`languages/${name}.json`)));
    const tokens = context.IbudoSyntax.highlight('hello 123', language, grammars);
    assert.ok(Array.isArray(tokens), language);
  }
});
test('Swift multiline state and UTF16 coordinates survive tokenization', async () => {
  const source = '/* start\ncomment 👩🏽‍💻\n*/\nlet value = "café"';
  const tokens = context.IbudoSyntax.highlight(source, 'swift', [await json('languages/swift.json')]);
  assert.ok(new Set(tokens.map(t => t.color)).size > 1);
  assert.ok(tokens.every(t => t.offset >= 0 && t.offset + t.length <= source.length));
  const comment = tokens.find(t => source.slice(t.offset, t.offset + t.length).includes('comment'));
  assert.ok(comment);
  assert.equal(comment.color, tokens[0].color);
});
