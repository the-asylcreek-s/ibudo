import Foundation
import IbudoCore
import IbudoWebAssets
import JavaScriptCore
internal import NativeOniguruma

/// One JavaScriptCore context running the bundled Shiki engine. Confined to the highlighter's queue.
extension NativeSyntaxHighlighter {
  final class Engine {
    let context: JSContext
    let root: URL
    struct Language: Decodable {
      let canonical: String
      let grammars: [String]
    }
    let languages: [String: Language]
    /// Grammar names (a canonical language is the grammar of the same name) already registered in the context.
    var loaded = Set<String>()

    init(themeJSON: String) throws {
      guard let root = IbudoWebAssets.bundle.url(forResource: "NativeSyntax", withExtension: nil),
        let context = JSContext()
      else { throw Failure.missingResources }
      self.root = root
      self.context = context
      languages = try JSONDecoder().decode(
        [String: Language].self, from: Data(contentsOf: root.appendingPathComponent("languages.json")))
      ibudo_oniguruma_install(context.jsGlobalContextRef)
      context.evaluateScript(try String(contentsOf: root.appendingPathComponent("engine.js"), encoding: .utf8))
      context.evaluateScript("IbudoSyntax.initialize(\(themeJSON))")
      guard context.exception == nil else { throw Failure.engineInitialization }
    }

    func setTheme(_ themeJSON: String) throws {
      context.exception = nil
      context.evaluateScript("IbudoSyntax.setTheme(\(themeJSON))")
      guard context.exception == nil else { throw Failure.engineInitialization }
    }

    func isCold(_ language: String) -> Bool {
      languages[language.lowercased()].map { !loaded.contains($0.canonical) } ?? false
    }

    func highlight(_ source: String, language: String) throws -> [NativeSyntaxToken] {
      guard let entry = languages[language.lowercased()] else { return [] }
      let canonical = entry.canonical
      // Raw JSON text: JavaScriptCore parses it directly, and grammars it already holds are not sent again.
      var grammars: [String] = []
      if !loaded.contains(canonical) {
        grammars = try entry.grammars.filter { !loaded.contains($0) }.map {
          try String(contentsOf: root.appendingPathComponent("languages/\($0).json"), encoding: .utf8)
        }
      }
      context.exception = nil
      guard let result = context.objectForKeyedSubscript("IbudoSyntax")?
        .objectForKeyedSubscript("highlight")?.call(withArguments: [source, canonical, grammars]),
        context.exception == nil
      else { throw Failure.tokenization }
      loaded.formUnion(entry.grammars)
      // An interrupted tokenization must be retried on a later request.
      if result.isNull { throw Failure.tokenizationTimedOut }
      return try tokens(from: result, utf16Count: source.utf16.count)
    }

    /// Reads the engine's packed `Int32Array` of `[offset, length, paletteIndex, ...]` straight from its buffer.
    private func tokens(from result: JSValue, utf16Count: Int) throws -> [NativeSyntaxToken] {
      let stride = 3 * MemoryLayout<Int32>.size
      guard let palette = result.objectForKeyedSubscript("palette")?.toArray() as? [String],
        palette.allSatisfy(Self.isHexColor),
        let packed = result.objectForKeyedSubscript("tokens"),
        let global = context.jsGlobalContextRef
      else { throw Failure.tokenization }
      let value = packed.jsValueRef
      guard JSValueGetTypedArrayType(global, value, nil) == kJSTypedArrayTypeInt32Array,
        let object = JSValueToObject(global, value, nil)
      else { throw Failure.tokenization }
      let byteLength = JSObjectGetTypedArrayByteLength(global, object, nil)
      let count = byteLength / stride
      guard byteLength % stride == 0, count <= 250_000 else { throw Failure.tokenization }
      guard count > 0 else { return [] }
      guard let base = JSObjectGetTypedArrayBytesPtr(global, object, nil) else { throw Failure.tokenization }
      let buffer = UnsafeRawBufferPointer(start: base, count: byteLength)
      var tokens: [NativeSyntaxToken] = []
      tokens.reserveCapacity(count)
      for index in 0..<count {
        let at = index * stride
        let offset = Int(buffer.loadUnaligned(fromByteOffset: at, as: Int32.self))
        let length = Int(buffer.loadUnaligned(fromByteOffset: at + 4, as: Int32.self))
        let color = Int(buffer.loadUnaligned(fromByteOffset: at + 8, as: Int32.self))
        guard offset >= 0, length > 0, offset <= utf16Count - length, palette.indices.contains(color)
        else { throw Failure.tokenization }
        tokens.append(NativeSyntaxToken(offset: offset, length: length, color: palette[color]))
      }
      return tokens
    }

    private static func isHexColor(_ color: String) -> Bool {
      let bytes = Array(color.utf8)
      return bytes.count == 7 && bytes[0] == UInt8(ascii: "#")
        && bytes.dropFirst().allSatisfy { $0.isHexDigit }
    }
  }
}

private extension UInt8 {
  var isHexDigit: Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(self)
      || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(self)
  }
}
