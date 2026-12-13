// Shiki regex engine over the native Oniguruma scanner the host installs as globalThis.__ibudoOniguruma.
// Mirrors @shikijs/engine-oniguruma's OnigScanner so vscode-textmate sees identical results.
const UNMATCHED = 4294967295; // Shiki reads an unmatched group's -1 back from the WASM heap as an unsigned offset.

export function createNativeOnigurumaEngine(binding = globalThis.__ibudoOniguruma) {
  if (!binding) throw new Error('Native Oniguruma is not installed');
  const results = new Int32Array(2001);

  class NativeString {
    constructor(content) {
      this.content = content;
      this.handle = binding.createString(content);
    }
    dispose() {
      binding.disposeString(this.handle);
    }
  }

  class NativeScanner {
    constructor(patterns) {
      this.handle = binding.createScanner(patterns);
    }
    dispose() {
      binding.disposeScanner(this.handle);
    }
    findNextMatchSync(string, startPosition, options) {
      const owned = typeof string === 'string' ? new NativeString(string) : null;
      const count = binding.findNextMatch(this.handle, (owned ?? string).handle, startPosition,
        typeof options === 'number' ? options : 0, results);
      owned?.dispose();
      if (count < 0) return null;
      const captureIndices = [];
      for (let i = 0; i < count; i++) {
        const start = results[1 + 2 * i] < 0 ? UNMATCHED : results[1 + 2 * i];
        const end = results[2 + 2 * i] < 0 ? UNMATCHED : results[2 + 2 * i];
        captureIndices.push({ start, end, length: end - start });
      }
      return { index: results[0], captureIndices };
    }
  }

  return {
    createScanner: patterns => new NativeScanner(patterns.map(p => typeof p === 'string' ? p : p.source)),
    createString: content => new NativeString(content),
  };
}
