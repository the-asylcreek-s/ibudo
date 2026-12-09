import { createHighlighterCoreSync } from 'shiki/core';
import { createNativeOnigurumaEngine } from './native-engine.mjs';

let highlighter;
let themeName;
export function initialize(theme) {
  themeName = theme.name;
  highlighter = createHighlighterCoreSync({ engine: createNativeOnigurumaEngine(), themes: [theme], langs: [] });
}

export function highlight(source, language, grammars) {
  if (!highlighter) throw new Error('Native syntax engine is not initialized');
  const cold = !highlighter.getLoadedLanguages().includes(language);
  if (cold) highlighter.loadLanguageSync(...grammars);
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
  let result;
  try {
    for (let attempt = 0; attempt < (cold ? 2 : 1); attempt++) {
      try {
        result = highlighter.codeToTokens(source, {
          lang: language, theme: themeName,
          tokenizeMaxLineLength: 10000, tokenizeTimeLimit: 500,
        });
        break;
      } catch (error) {
        if (error !== timedOut) throw error;
      }
    }
  } finally {
    grammar.tokenizeLine2 = tokenizeLine;
  }
  if (!result) return null;
  const tokens = [];
  for (const line of result.tokens) {
    for (const token of line) {
      if (!token.content.length || !/^#[0-9a-f]{6}$/i.test(token.color ?? '')) continue;
      tokens.push({ offset: token.offset, length: token.content.length, color: token.color });
      if (tokens.length > 50000) return [];
    }
  }
  return tokens;
}
