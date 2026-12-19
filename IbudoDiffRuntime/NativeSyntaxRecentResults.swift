import CryptoKit
import Foundation
import IbudoCore

/// A refresh can cancel a request mid-tokenization; keeping finished results lets the retry reuse that work.
/// Hash-keyed so lookups compare 32-byte digests instead of whole sources, and bounded by bytes
/// because token arrays of large files dwarf any entry-count limit.
struct NativeSyntaxRecentResults {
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

  let byteBudget: Int
  private(set) var totalBytes = 0
  private var entries: [Key: Entry] = [:]
  /// Least recently used first.
  private var order: [Key] = []

  init(byteBudget: Int = 32 * 1_024 * 1_024) { self.byteBudget = byteBudget }

  /// The fixed overhead keeps empty results from being free.
  static func cost(of tokens: [NativeSyntaxToken]) -> Int {
    tokens.count * MemoryLayout<NativeSyntaxToken>.stride + 128
  }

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
    remove(key)
    let cost = Self.cost(of: tokens)
    guard cost <= byteBudget else { return }
    entries[key] = Entry(tokens: tokens, coveredLines: coveredLines)
    totalBytes += cost
    touch(key)
    while totalBytes > byteBudget { remove(order[0]) }
  }

  mutating func removeAll() {
    entries.removeAll()
    order.removeAll()
    totalBytes = 0
  }

  private mutating func remove(_ key: Key) {
    guard let entry = entries.removeValue(forKey: key) else { return }
    totalBytes -= Self.cost(of: entry.tokens)
    order.removeAll { $0 == key }
  }

  private mutating func touch(_ key: Key) {
    if let index = order.firstIndex(of: key) { order.remove(at: index) }
    order.append(key)
  }
}
