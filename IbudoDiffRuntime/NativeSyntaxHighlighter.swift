import Foundation
import IbudoCore
import IbudoWebAssets
import JavaScriptCore
import os

/// JavaScriptCore and all its values are confined to one background queue.
public final class NativeSyntaxHighlighter: @unchecked Sendable {
  public static let shared = NativeSyntaxHighlighter()

  private let queue = DispatchQueue(label: "com.ibudo.native-syntax", qos: .utility)
  private var engine: Engine?
  /// A refresh can cancel a request mid-tokenization; keeping finished results lets the retry reuse that work.
  private var recent = RecentResults(capacity: 4)
  private let signposter = OSSignposter(subsystem: "com.ibudo.app", category: "NativeSyntax")

  public init() {}

  public func highlight(_ source: String, language: String) async throws -> [NativeSyntaxToken] {
    try Task.checkCancellation()
    guard source.utf8.count <= 262_144,
      !source.split(separator: "\n", omittingEmptySubsequences: false).contains(where: {
        $0.utf16.count > 10_000
      })
    else { return [] }
    let cancelled = CancellationFlag()
    let timingRecorder = NativeSyntaxTimingRecorder.current
    let enqueued = ContinuousClock.now
    let result: [NativeSyntaxToken] = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async { [self] in
          let dequeued = ContinuousClock.now
          var coldLanguage = false
          var cached = false
          defer {
            timingRecorder?.record(NativeSyntaxTiming(
              queueMilliseconds: Self.milliseconds(enqueued, dequeued),
              engineMilliseconds: Self.milliseconds(dequeued, .now),
              coldLanguage: coldLanguage, cached: cached))
          }
          do {
            guard !cancelled.value else { throw CancellationError() }
            let key = RecentResults.Key(language: language.lowercased(), source: source)
            if let tokens = recent.tokens(for: key) {
              cached = true
              continuation.resume(returning: tokens)
              return
            }
            let interval = signposter.beginInterval(
              "Tokenize", "language=\(language, privacy: .public) bytes=\(source.utf8.count)")
            var tokenCount = 0
            defer { signposter.endInterval("Tokenize", interval, "tokens=\(tokenCount)") }
            if engine == nil { engine = try Engine() }
            guard !cancelled.value else { throw CancellationError() }
            coldLanguage = engine!.isCold(language)
            let tokens = try engine!.highlight(source, language: language)
            tokenCount = tokens.count
            recent.insert(tokens, for: key)
            continuation.resume(returning: tokens)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: { cancelled.cancel() }
    // Cancellation cannot interrupt a synchronous JavaScriptCore call.
    try Task.checkCancellation()
    return result
  }
}

private extension NativeSyntaxHighlighter {
  static func milliseconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: end).components
    return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
  }

  struct RecentResults {
    struct Key: Hashable {
      let language: String
      let source: String
    }

    let capacity: Int
    private var entries: [(key: Key, tokens: [NativeSyntaxToken])] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func tokens(for key: Key) -> [NativeSyntaxToken]? {
      guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
      let entry = entries.remove(at: index)
      entries.append(entry)
      return entry.tokens
    }

    mutating func insert(_ tokens: [NativeSyntaxToken], for key: Key) {
      entries.removeAll { $0.key == key }
      entries.append((key, tokens))
      if entries.count > capacity { entries.removeFirst() }
    }
  }

  final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var value: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
  }

  enum Failure: Error {
    case missingResources
    case engineInitialization
    case tokenization
  }

  final class Engine {
    let context: JSContext
    let root: URL
    struct Language: Decodable {
      let canonical: String
      let grammars: [String]
    }
    let languages: [String: Language]
    var loaded = Set<String>()

    init() throws {
      guard let root = IbudoWebAssets.bundle.url(forResource: "NativeSyntax", withExtension: nil),
        let context = JSContext()
      else { throw Failure.missingResources }
      self.root = root
      self.context = context
      languages = try JSONDecoder().decode(
        [String: Language].self, from: Data(contentsOf: root.appendingPathComponent("languages.json")))
      context.evaluateScript(try String(contentsOf: root.appendingPathComponent("engine.js"), encoding: .utf8))
      let wasm = try Data(contentsOf: root.appendingPathComponent("onig.wasm"))
      let theme = try String(contentsOf: root.appendingPathComponent("theme.json"), encoding: .utf8)
      context.setObject(Array(wasm), forKeyedSubscript: "wasmBytes" as NSString)
      context.evaluateScript("IbudoSyntax.initialize(wasmBytes, \(theme)).then(() => { globalThis.ready = true; }, () => { globalThis.ready = false; });")
      guard context.exception == nil, context.objectForKeyedSubscript("ready")?.toBool() == true else {
        throw Failure.engineInitialization
      }
      context.evaluateScript("delete globalThis.wasmBytes")
    }

    func isCold(_ language: String) -> Bool {
      languages[language.lowercased()].map { !loaded.contains($0.canonical) } ?? false
    }

    func highlight(_ source: String, language: String) throws -> [NativeSyntaxToken] {
      guard let entry = languages[language.lowercased()] else { return [] }
      let canonical = entry.canonical
      var grammars: Any = []
      if !loaded.contains(canonical) {
        grammars = try entry.grammars.map { name in
          try JSONSerialization.jsonObject(
            with: Data(contentsOf: root.appendingPathComponent("languages/\(name).json")))
        }
      }
      context.exception = nil
      guard let result = context.objectForKeyedSubscript("IbudoSyntax")?
        .objectForKeyedSubscript("highlight")?.call(withArguments: [source, canonical, grammars]),
        context.exception == nil,
        let values = result.toArray(), values.count <= 50_000
      else { throw Failure.tokenization }
      loaded.insert(canonical)
      let data = try JSONSerialization.data(withJSONObject: values)
      let tokens = try JSONDecoder().decode([NativeSyntaxToken].self, from: data)
      let count = source.utf16.count
      guard tokens.allSatisfy({ $0.offset >= 0 && $0.length > 0 && $0.offset <= count - $0.length })
      else { throw Failure.tokenization }
      return tokens
    }
  }
}
