# Native syntax assets

This package owns native highlighting dependencies independently of the web Changes pane. It pins Shiki 4.3.1 and Rolldown 1.1.5. Runtime rendering uses JavaScriptCore and AppKit, with no browser, network, Node process, or installed CLI.

From the repository root:

```
just native-syntax-install
just native-syntax-build
```

Commit the lockfile and generated `IbudoWebAssets/NativeSyntax` resources. App builds consume those resources without running a JavaScript package manager. SwiftPM copies the same directory into its resource bundle; Xcode copies it into the app.

The build includes Shiki core and all 235 language registrations. The theme is supplied at runtime. Canonical names, aliases, and grammar file extensions resolve through `languages.json`; each entry lists its transitive grammar dependencies. Registrations are deduplicated on disk and loaded on demand. Grammar definitions are shipped as data, not evaluated as JavaScript.

Shiki's regular expressions run on native Oniguruma 6.9.10 (`vendor/oniguruma`), which the Swift runtime installs into the JavaScriptCore context before loading `engine.js`; `native-engine.mjs` adapts it to Shiki's engine interface. JavaScriptCore ran the equivalent `onig.wasm` about 11× slower warm and 15–30× slower on a cold grammar, with identical tokens.

The Swift runtime uses one serial background queue and reuses its highlighter. It returns only UTF-16 ranges and foreground colors; fonts, wrapping, word-change backgrounds, and comment selection remain native. Sources larger than 2 MiB remain plain. Lines of 10,000 or more UTF-16 units are skipped individually and the rest of the source still colours. Shiki's per-line tokenization limit is 2000 ms; incomplete tokenization falls back to plain text, with one retry for a cold grammar whose scanner compilation consumed the budget. A timeout leaves the result uncached so a later request can tokenize the source again. Output is capped at 250,000 tokens. Results are cached by source digest, bounded to 32 MiB, and dropped after 120 s idle or a theme switch. These limits are safeguards, not a hard deadline: cancellation cannot interrupt JavaScriptCore while it executes a synchronous call.

`engine.mjs` uses Shiki's tokens-only primitive (no HTML/hast rendering) and returns tokens as one packed `Int32Array` of `[offset, length, paletteIndex, ...]` plus a palette of validated `#rrggbb` colors; Swift reads the buffer directly. Themes swap in place (`IbudoSyntax.setTheme`) and grammars cross the bridge as raw JSON text, only the ones the context has not loaded. Callers that only need the first N lines pass `maxLine`; tokenizing stops there and the cache never lets a truncated result answer a larger request.

`licenses/syntax-highlighter.txt`, which `just third-party-notices` copies into the app's notices, includes the installed packages' distributed license files, including the Shiki grammar and theme packages, and Oniguruma's BSD notice from `vendor/oniguruma/COPYING`.
