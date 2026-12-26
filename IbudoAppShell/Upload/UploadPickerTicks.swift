import Foundation
import IbudoCore
import Observation

/// What the source pane has ticked, and what that adds up to.
@MainActor @Observable
public final class UploadPickerTicks {
  private enum Count {
    case counting
    case ready([CopyItem])
    case blocked(reason: String)
  }

  private static let tooManyFiles = "More than 10,000 files. Pick a smaller folder."

  public private(set) var selection = CopySelection()
  private var count = Count.ready([])
  private var countTask: Task<Void, Never>?
  private var scanner: CopyFolderScanner?
  private var anchor: String?
  private let source: UploadPickerBrowser
  private let list: @MainActor (UploadPickerEndpoint, String) async throws -> UploadPickerListing

  init(
    source: UploadPickerBrowser,
    list: @escaping @MainActor (UploadPickerEndpoint, String) async throws -> UploadPickerListing
  ) {
    self.source = source
    self.list = list
    source.filtersChanged = { [weak self] in self?.recount() }
  }

  /// What would be copied, in path order. Empty until everything is counted.
  var items: [CopyItem] {
    if case .ready(let items) = count { items } else { [] }
  }
  public var isBlocked: Bool {
    if case .blocked = count { true } else { false }
  }
  public var summary: String {
    if selection.ticked.isEmpty { return "Nothing selected" }
    switch count {
    case .counting: return "Counting…"
    case .blocked(let reason): return reason
    case .ready(let items):
      let folders = items.count { $0.entry.isDirectory }
      var parts = [
        [(folders, "folder"), (items.count - folders, "file")].filter { $0.0 > 0 }
          .map { Self.counted($0.0, $0.1) }.joined(separator: ", ")
      ]
      if folders > 0 { parts.append(Self.counted(Self.fileCount(items), "file")) }
      let bytes = items.reduce(0) { $0 + ($1.contents?.bytes ?? $1.entry.size) }
      parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
      return parts.joined(separator: " · ")
    }
  }
  public var hiddenNames: [String] {
    Set(items.flatMap { $0.contents?.hidden ?? [] }).sorted()
  }
  public var omissionSummary: String? {
    var parts: [String] = []
    let hidden = hiddenNames
    if !hidden.isEmpty {
      let more = hidden.count > 3 ? " and \(hidden.count - 3) more" : ""
      parts.append("Hidden, not copied: " + hidden.prefix(3).joined(separator: ", ") + more)
    }
    let links = items.reduce(0) { $0 + ($1.contents?.links ?? 0) }
    if links > 0 { parts.append(Self.counted(links, "link") + " not copied") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  func toggle(_ entry: UploadPickerEntry, visible: [UploadPickerEntry], shift: Bool) {
    if shift, let start = visible.firstIndex(where: { $0.path == anchor }),
      let end = visible.firstIndex(where: { $0.path == entry.path })
    {
      for row in visible[min(start, end)...max(start, end)]
      where selection.state(of: row.path) != .on {
        tick(row)
      }
    } else if selection.state(of: entry.path) == .on {
      selection.untick(entry.path)
    } else {
      tick(entry)
    }
    anchor = entry.path
    recount()
  }
  func untick(_ path: String) {
    selection.untick(path)
    recount()
  }
  func clear() {
    stopCounting()
    selection = CopySelection()
    count = .ready([])
    scanner = nil
    anchor = nil
  }
  public func stopCounting() { countTask?.cancel() }

  private func tick(_ entry: UploadPickerEntry) {
    let afresh = entry.isDirectory && selection.state(of: entry.path) == .off
    var next = selection
    var unlisted: [String] = []
    next.tick(entry) { path in
      if let children = source.children[path] { return children }
      unlisted.append(path)
      return []
    }
    // Without a folder's listing, the rest of what it holds cannot stay excluded.
    guard unlisted.isEmpty else { return unlisted.forEach(source.load) }
    selection = next
    if afresh { scanner?.forget(entry.path) }
  }
  private func recount() {
    stopCounting()
    let ticked = selection.ticked.values.sorted { $0.path < $1.path }
    guard ticked.contains(where: \.isDirectory) else {
      count = Self.limited(ticked.map { CopyItem(entry: $0) })
      return
    }
    count = .counting
    let excluded = selection.excluded
    let filters = source.filters
    let scanner = scanner ?? makeScanner()
    self.scanner = scanner
    countTask = Task {
      do {
        var items: [CopyItem] = []
        for entry in ticked {
          let contents =
            entry.isDirectory
            ? try await scanner.contents(of: entry, excluded: excluded, filters: filters) : nil
          try Task.checkCancellation()
          items.append(CopyItem(entry: entry, contents: contents))
        }
        count = Self.limited(items)
      } catch {
        guard !Task.isCancelled else { return }
        count = .blocked(reason: Self.message(error))
      }
    }
  }
  private func makeScanner() -> CopyFolderScanner {
    let endpoint = source.endpoint
    return CopyFolderScanner { [list] in try await list(endpoint, $0) }
  }
  private static func fileCount(_ items: [CopyItem]) -> Int {
    items.reduce(0) { $0 + ($1.contents?.files.count ?? 1) }
  }
  private static func limited(_ items: [CopyItem]) -> Count {
    fileCount(items) > CopyFolderScanner.maximumFiles
      ? .blocked(reason: tooManyFiles) : .ready(items)
  }
  private static func message(_ error: any Error) -> String {
    switch error {
    case CopyFolderScanError.incomplete(let path, let total):
      "\(path) has \(total.formatted()) entries, too many to copy as a folder."
    case CopyFolderScanError.unreadable(let path, let underlying):
      "\(path): \(UploadPickerBrowser.message(underlying))"
    case CopyFolderScanError.tooManyFiles: tooManyFiles
    default: error.localizedDescription
    }
  }
  private static func counted(_ count: Int, _ noun: String) -> String {
    "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
  }
}
