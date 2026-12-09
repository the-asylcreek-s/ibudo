import Foundation
import IbudoCore
import IbudoWebAssets
import JavaScriptCore
internal import NativeOniguruma
import os

/// JavaScriptCore and all its values are confined to one background queue.
public final class NativeSyntaxHighlighter: @unchecked Sendable {
  public static let shared = NativeSyntaxHighlighter()

  private let queue = DispatchQueue(label: "com.ibudo.native-syntax", qos: .utility)
  private var engine: Engine?
  /// Shiki theme JSON for the next engine. `nil` means the bundled Gruvbox Dark Hard.
  private var themeJSON: String?
  /// A refresh can cancel a request mid-tokenization; keeping finished results lets the retry reuse that work.
  private var recent = RecentResults(capacity: 4)
  private var idleRelease: DispatchWorkItem?
  /// The engine holds tens of MB (JavaScriptCore heap, compiled Oniguruma regexes, loaded grammars),
  /// so it is dropped once highlighting goes quiet. With native Oniguruma a rebuild costs
  /// tens of milliseconds per language, so a short quiet window is enough.
  private let idleLifetime: DispatchTimeInterval
  private let signposter = OSSignposter(subsystem: "com.ibudo.app", category: "NativeSyntax")

  public init(idleLifetime: DispatchTimeInterval = .seconds(120)) {
    self.idleLifetime = idleLifetime
  }

  enum Failure: Error {
    case missingResources
    case engineInitialization
    case tokenizationTimedOut
    case tokenization
  }

  var isEngineLoaded: Bool { queue.sync { engine != nil } }

  /// Switches the colours for later requests. Callers must discard results they requested earlier.
  public func setTheme(_ theme: ThemeDefinition) {
    guard let json = try? theme.textMateThemeJSON() else { return }
    queue.async { [self] in
      themeJSON = json
      engine = nil
      recent.removeAll()
    }
  }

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
          defer { scheduleIdleRelease() }
          let dequeued = ContinuousClock.now
          var coldLanguage = false
          var cached = false
          let result = Result { () throws -> [NativeSyntaxToken] in
            guard !cancelled.value else { throw CancellationError() }
            let key = RecentResults.Key(language: language.lowercased(), source: source)
            if let tokens = recent.tokens(for: key) {
              cached = true
              return tokens
            }
            let interval = signposter.beginInterval(
              "Tokenize", "language=\(language, privacy: .public) bytes=\(source.utf8.count)")
            var tokenCount = 0
            defer { signposter.endInterval("Tokenize", interval, "tokens=\(tokenCount)") }
            if engine == nil { engine = try Engine(themeJSON: themeJSON ?? Self.defaultThemeJSON()) }
            guard !cancelled.value else { throw CancellationError() }
            coldLanguage = engine!.isCold(language)
            let tokens = try engine!.highlight(source, language: language)
            tokenCount = tokens.count
            recent.insert(tokens, for: key)
            return tokens
          }
          // Record before resuming so the caller always sees this call's timing.
          timingRecorder?.record(NativeSyntaxTiming(
            queueMilliseconds: Self.milliseconds(enqueued, dequeued),
            engineMilliseconds: Self.milliseconds(dequeued, .now),
            coldLanguage: coldLanguage, cached: cached))
          continuation.resume(with: result)
        }
      }
    } onCancel: { cancelled.cancel() }
    // Cancellation cannot interrupt a synchronous JavaScriptCore call.
    try Task.checkCancellation()
    return result
  }
}

private extension NativeSyntaxHighlighter {
  /// The bundled VS Code Gruvbox Dark Hard, which the highlighter used before themes were switchable.
  static func defaultThemeJSON() throws -> String {
    guard let directory = IbudoWebAssets.bundledThemesDirectory else { throw Failure.missingResources }
    let file = directory.appendingPathComponent("gruvbox-dark-hard.json")
    return try VSCodeThemeMapper.definition(
      id: "bundled:gruvbox-dark-hard", fileURL: file, within: directory
    ).textMateThemeJSON()
  }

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

    mutating func removeAll() { entries.removeAll() }
  }

  /// Runs on `queue`.
  func scheduleIdleRelease() {
    idleRelease?.cancel()
    let release = DispatchWorkItem { [weak self] in
      self?.engine = nil
      self?.recent.removeAll()
    }
    idleRelease = release
    queue.asyncAfter(deadline: .now() + idleLifetime, execute: release)
  }

  final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var value: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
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
        context.exception == nil
      else { throw Failure.tokenization }
      loaded.insert(canonical)
      // An interrupted tokenization must be retried on a later request.
      if result.isNull { throw Failure.tokenizationTimedOut }
      guard let values = result.toArray(), values.count <= 50_000 else { throw Failure.tokenization }
      let data = try JSONSerialization.data(withJSONObject: values)
      let tokens = try JSONDecoder().decode([NativeSyntaxToken].self, from: data)
      let count = source.utf16.count
      guard tokens.allSatisfy({ $0.offset >= 0 && $0.length > 0 && $0.offset <= count - $0.length })
      else { throw Failure.tokenization }
      return tokens
    }
  }
}
