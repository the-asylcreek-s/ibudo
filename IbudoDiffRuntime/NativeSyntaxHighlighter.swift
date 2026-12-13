import CryptoKit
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
  /// Distinguishes results by the theme that coloured them.
  private var themeID = 0
  /// A refresh can cancel a request mid-tokenization; keeping finished results lets the retry reuse that work.
  private var recent = RecentResults(capacity: 64)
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

  /// Test seam: how many JavaScriptCore contexts this highlighter has created.
  var engineBuildCount: Int { queue.sync { enginesBuilt } }
  private var enginesBuilt = 0

  /// Switches the colours for later requests. Callers must discard results they requested earlier.
  /// A live engine keeps its context, loaded grammars and compiled regexes and only swaps the theme.
  public func setTheme(_ theme: ThemeDefinition) {
    guard let json = try? theme.textMateThemeJSON() else { return }
    queue.async { [self] in
      themeJSON = json
      themeID += 1
      recent.removeAll()
      do { try engine?.setTheme(json) } catch { engine = nil }
    }
  }

  /// - Parameter maxLine: Only the first `maxLine` lines need colors. Defaults to ``NativeSyntaxLineLimit/current``.
  ///   The returned tokens for those lines are identical to a full highlight; later lines may be missing.
  public func highlight(_ source: String, language: String, maxLine: Int? = nil) async throws -> [NativeSyntaxToken] {
    try Task.checkCancellation()
    let maxLine = maxLine ?? NativeSyntaxLineLimit.current
    if let maxLine, maxLine < 1 { return [] }
    let prefix = maxLine.flatMap { Self.leadingLines(of: source, count: $0) }
    let target = prefix ?? source
    guard target.utf8.count <= 2 * 1_024 * 1_024,
      !Self.hasOverlongLine(target, maxUTF16: 10_000)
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
            let key = RecentResults.Key(language: language.lowercased(), themeID: themeID, source: source)
            if let tokens = recent.tokens(for: key, maxLine: maxLine) {
              cached = true
              return tokens
            }
            let interval = signposter.beginInterval(
              "Tokenize", "language=\(language, privacy: .public) bytes=\(target.utf8.count)")
            var tokenCount = 0
            defer { signposter.endInterval("Tokenize", interval, "tokens=\(tokenCount)") }
            if engine == nil {
              engine = try Engine(themeJSON: themeJSON ?? Self.defaultThemeJSON())
              enginesBuilt += 1
            }
            guard !cancelled.value else { throw CancellationError() }
            coldLanguage = engine!.isCold(language)
            let tokens = try engine!.highlight(target, language: language)
            tokenCount = tokens.count
            recent.insert(tokens, for: key, coveredLines: prefix == nil ? nil : maxLine)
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

  /// Scans line lengths without allocating a split array. A line's UTF-16 count never exceeds its
  /// UTF-8 byte count, so only lines longer than `maxUTF16` bytes inspect UTF-16 length.
  static func hasOverlongLine(_ source: String, maxUTF16: Int) -> Bool {
    let utf8 = source.utf8
    var lineStart = utf8.startIndex
    var lineBytes = 0
    var index = lineStart
    while index < utf8.endIndex {
      if utf8[index] == UInt8(ascii: "\n") {
        if lineBytes > maxUTF16, source[lineStart..<index].utf16.count > maxUTF16 {
          return true
        }
        index = utf8.index(after: index)
        lineStart = index
        lineBytes = 0
        continue
      }
      lineBytes += 1
      index = utf8.index(after: index)
    }
    return lineBytes > maxUTF16 && source[lineStart..<utf8.endIndex].utf16.count > maxUTF16
  }

  /// The first `count` lines without their terminator, or nil when the source has no more lines than that.
  /// Tokenizing is forward-only, so a prefix yields the same tokens for the lines it keeps.
  static func leadingLines(of source: String, count: Int) -> String? {
    let utf8 = source.utf8
    var seen = 0
    var index = utf8.startIndex
    while index < utf8.endIndex {
      if utf8[index] == UInt8(ascii: "\n") {
        seen += 1
        if seen == count { return String(source[..<index]) }
      }
      index = utf8.index(after: index)
    }
    return nil
  }

  /// Hash-keyed so lookups compare 32-byte digests instead of whole sources.
  struct RecentResults {
    struct Key: Hashable {
      let language: String
      let themeID: Int
      let utf8Count: Int
      let digest: SHA256Digest

      init(language: String, themeID: Int, source: String) {
        self.language = language
        self.themeID = themeID
        var source = source
        utf8Count = source.utf8.count
        digest = source.withUTF8 { SHA256.hash(data: UnsafeRawBufferPointer($0)) }
      }
    }

    private struct Entry {
      let tokens: [NativeSyntaxToken]
      /// Lines tokenized, or nil when the whole source was.
      let coveredLines: Int?
    }

    let capacity: Int
    private var entries: [Key: Entry] = [:]
    /// Least recently used first.
    private var order: [Key] = []

    init(capacity: Int) { self.capacity = capacity }

    /// A full result satisfies any `maxLine`; a truncated one only requests up to the lines it covered.
    mutating func tokens(for key: Key, maxLine: Int?) -> [NativeSyntaxToken]? {
      guard let entry = entries[key] else { return nil }
      if let covered = entry.coveredLines {
        guard let maxLine, maxLine <= covered else { return nil }
      }
      touch(key)
      return entry.tokens
    }

    mutating func insert(_ tokens: [NativeSyntaxToken], for key: Key, coveredLines: Int?) {
      entries[key] = Entry(tokens: tokens, coveredLines: coveredLines)
      touch(key)
      if order.count > capacity { entries[order.removeFirst()] = nil }
    }

    mutating func removeAll() {
      entries.removeAll()
      order.removeAll()
    }

    private mutating func touch(_ key: Key) {
      if let index = order.firstIndex(of: key) { order.remove(at: index) }
      order.append(key)
    }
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
}
