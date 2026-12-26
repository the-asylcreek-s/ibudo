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
  /// What stays behind, with the first `names` hidden names. The full list goes into a tooltip.
  public func omissions(names: Int = .max) -> String? {
    let hidden = Set(items.flatMap { $0.contents?.hidden ?? [] }).sorted()
    let links = items.reduce(0) { $0 + ($1.contents?.links ?? 0) }
    if hidden.isEmpty { return links > 0 ? Self.counted(links, "link") + " not copied" : nil }
    var text = "Hidden, not copied: " + hidden.prefix(names).joined(separator: ", ")
    if hidden.count > names { text += " and \(hidden.count - names) more" }
    if links > 0 { text += " · " + Self.counted(links, "link") }
    return text
  }

  func toggle(_ entry: UploadPickerEntry, visible: [UploadPickerEntry], shift: Bool) {
    if shift, let start = visible.firstIndex(where: { $0.path == anchor }),
      let end = visible.firstIndex(where: { $0.path == entry.path })
    {
      for row in visible[min(start, end)...max(start, end)]
      where selection.state(of: row.path) != .on {
        tick(row)
      }
    } else if !shift, selection.state(of: entry.path) == .on {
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
