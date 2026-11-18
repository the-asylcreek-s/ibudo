# NativeOniguruma

Oniguruma 6.9.10 compiled natively for Shiki in JavaScriptCore, replacing `onig.wasm`.

- `Sources/NativeOniguruma/onig/` holds unmodified files from
  https://github.com/kkos/oniguruma/releases/download/v6.9.10/onig-6.9.10.tar.gz
  (SHA-256 `2a5cfc5ae259e4e97f86b68dfffc152cdaffe94e2060b770cb827238d769fc05`): the core, Unicode, ASCII and UTF-8
  sources only. `config.h` is the output of `./configure --disable-posix-api` on arm64 macOS.
- `NativeOniguruma.c` ports the scanner from vscode-oniguruma's `src/onig.cc`, which Shiki's `onig.wasm` is built
  from, so search semantics and UTF-16 offsets match it. `NativeSyntax/native-engine.mjs` adapts it to Shiki's
  regex engine interface.

Oniguruma is BSD-2-Clause licensed; see `COPYING`.
