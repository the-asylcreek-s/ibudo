import IbudoCore
import JavaScriptCore
import XCTest

@testable import IbudoDiffRuntime

final class NativeOnigurumaBindingSwiftPMTests: XCTestCase {
  private func makeContext() throws -> JSContext {
    try NativeSyntaxHighlighter.Engine(themeJSON: ThemeDefinition.gruvboxDark.textMateThemeJSON()).context
  }

  func testMatchOffsetsAreUTF16ForAsciiAndNonAsciiText() throws {
    let context = try makeContext()
    let result = context.evaluateScript("""
      (() => {
        const b = globalThis.__ibudoOniguruma;
        const out = new Int32Array(21);
        const find = (patterns, text, from) => {
          const scanner = b.createScanner(patterns);
          const string = b.createString(text);
          const count = b.findNextMatch(scanner, string, from, 0, out);
          b.disposeString(string);
          b.disposeScanner(scanner);
          return count < 0 ? null : Array.from(out.slice(0, 1 + 2 * count));
        };
        return JSON.stringify([
          find(['x'], 'abcx', 0),
          find(['x'], '', 0),
          find(['x'], 'é😀x', 0),
          find(['(é)(😀)'], 'aé😀', 0),
          find(['b'], 'a😀b', 3),
          find(['z', 'y'], 'xyz', 0),
        ]);
      })()
      """)
    XCTAssertNil(context.exception)
    XCTAssertEqual(
      result?.toString(), "[[0,3,4],null,[0,3,4],[0,1,4,1,2,2,4],[0,3,4],[1,1,2]]")
  }

  func testScannerDisposeIsIdempotentAndSafeAgainstTheFinalizer() throws {
    let context = try makeContext()
    let result = context.evaluateScript("""
      (() => {
        const b = globalThis.__ibudoOniguruma;
        const scanner = b.createScanner(['a+', 'b']);
        const string = b.createString('aab');
        b.disposeScanner(scanner);
        b.disposeScanner(scanner);
        let message = '';
        try { b.findNextMatch(scanner, string, 0, 0, new Int32Array(9)); } catch (error) { message = error.message; }
        // Half are disposed, half are left for the garbage collector's finalizer.
        for (let i = 0; i < 200; i++) {
          const garbage = b.createScanner(['c+']);
          if (i % 2) b.disposeScanner(garbage);
        }
        return message;
      })()
      """)
    XCTAssertNil(context.exception)
    XCTAssertEqual(result?.toString(), "Scanner was disposed")
    JSGarbageCollect(context.jsGlobalContextRef)
    JSGarbageCollect(context.jsGlobalContextRef)
    let after = context.evaluateScript("""
      (() => {
        const b = globalThis.__ibudoOniguruma;
        const scanner = b.createScanner(['b']);
        const out = new Int32Array(3);
        const count = b.findNextMatch(scanner, b.createString('ab'), 0, 0, out);
        b.disposeScanner(scanner);
        return count + ':' + out[1];
      })()
      """)
    XCTAssertEqual(after?.toString(), "1:1")
  }
}
