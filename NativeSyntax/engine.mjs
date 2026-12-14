import { codeToTokensBase, createShikiPrimitive } from 'shiki/core';
import { createNativeOnigurumaEngine } from './native-engine.mjs';

const HEX_COLOR = /^#[0-9a-f]{6}$/i;
const MAX_TOKENS = 250000;

let highlighter;
let themeName;
// Shiki caches the last theme name it applied and skips re-applying when the name matches, so
// each setTheme gets a monotonic name. Two back-to-back swaps before a highlight never collide.
// Shiki keeps resolved theme entries by name (a few KB each), which is bounded in practice by
// rare user/appearance theme switches.
let themeSequence = 0;

function nameTheme(theme) {
  themeSequence += 1;
  themeName = `ibudo-${themeSequence}`;
  return { ...theme, name: themeName };
}

export function initialize(theme) {
  highlighter = createShikiPrimitive({
    engine: createNativeOnigurumaEngine(), themes: [nameTheme(theme)], langs: [],
  });
}

export function setTheme(theme) {
  if (!highlighter) throw new Error('Native syntax engine is not initialized');
  highlighter.loadThemeSync(nameTheme(theme));
}

/**
 * Returns `{ tokens, palette }` or null when tokenization was interrupted. `tokens` is a flat Int32Array of
 * [offset, length, paletteIndex, ...] in UTF-16 units; `palette` holds the validated `#rrggbb` colors.
 * `grammarJSON` lists only grammars the highlighter has not loaded yet, as raw JSON text.
 */
export function highlight(source, language, grammarJSON) {
  if (!highlighter) throw new Error('Native syntax engine is not initialized');
  const cold = !highlighter.getLoadedLanguages().includes(language);
  if (cold) highlighter.loadLanguageSync(...grammarJSON.map(text => JSON.parse(text)));
  const grammar = highlighter.getLanguage(language);
  const tokenizeLine = grammar.tokenizeLine2;
  const timedOut = Symbol('tokenization timed out');
  // Shiki ignores TextMate's stoppedEarly flag. Never publish that partial
  // line's final color or carry its incomplete grammar state into later lines.
  grammar.tokenizeLine2 = function (...args) {
    const result = tokenizeLine.apply(this, args);
    if (result.stoppedEarly) throw timedOut;
    return result;
  };
  let lines;
  try {
    for (let attempt = 0; attempt < (cold ? 2 : 1); attempt++) {
      try {
        lines = codeToTokensBase(highlighter, source, {
          lang: language, theme: themeName,
          tokenizeMaxLineLength: 10000, tokenizeTimeLimit: 2000,
        });
        break;
      } catch (error) {
        if (error !== timedOut) throw error;
      }
    }
  } finally {
    grammar.tokenizeLine2 = tokenizeLine;
  }
  if (!lines) return null;
  const palette = [];
  const paletteIndex = new Map();
  let packed = new Int32Array(3 * 4096);
  let count = 0;
  for (const line of lines) {
    for (const token of line) {
      const length = token.content.length;
      if (!length) continue;
      let index = paletteIndex.get(token.color);
      if (index === undefined) {
        if (!HEX_COLOR.test(token.color ?? '')) continue;
        index = palette.length;
        palette.push(token.color);
        paletteIndex.set(token.color, index);
      }
      if (count === MAX_TOKENS) return { tokens: packed.slice(0, 3 * count), palette };
      if (3 * count === packed.length) {
        const grown = new Int32Array(packed.length * 2);
        grown.set(packed);
        packed = grown;
      }
      packed[3 * count] = token.offset;
      packed[3 * count + 1] = length;
      packed[3 * count + 2] = index;
      count++;
    }
  }
  return { tokens: packed.slice(0, 3 * count), palette };
}
