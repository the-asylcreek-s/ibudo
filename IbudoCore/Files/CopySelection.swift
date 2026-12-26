import Foundation

/// What a copy picker's source pane has ticked. A ticked folder stands for everything inside it
/// except the excluded paths.
public struct CopySelection: Sendable {
  public enum State: Sendable { case off, on, mixed }

  public private(set) var ticked: [String: UploadPickerEntry] = [:]
  /// Always inside a ticked folder, and never inside one another.
  public private(set) var excluded: Set<String> = []

  public init() {}

  public func state(of path: String) -> State {
    guard Self.isInside(path, { ticked[$0] != nil }), !Self.isInside(path, excluded.contains)
    else { return .off }
    return excluded.contains { Self.contains(path, $0) } ? .mixed : .on
  }

  /// How many ticked items are inside an unticked folder.
  public func count(inside path: String) -> Int {
    ticked.keys.filter { $0 != path && Self.contains(path, $0) }.count
  }

  /// `children` must return every loaded child of a folder, including those a filter hides.
  public mutating func tick(
    _ entry: UploadPickerEntry, children: (String) -> [UploadPickerEntry]
  ) {
    let path = entry.path
    excluded = excluded.filter { !Self.contains(path, $0) }
    guard Self.isInside(path, { ticked[$0] != nil }) else {
      if entry.isDirectory { ticked = ticked.filter { !Self.contains(path, $0.key) } }
      ticked[path] = entry
      return
    }
    guard let folder = excluded.first(where: { Self.contains($0, path) }) else { return }
    excluded.remove(folder)
    var child = path
    while child != folder {
      let parent = (child as NSString).deletingLastPathComponent
      excluded.formUnion(children(parent).map(\.path).filter { $0 != child })
      child = parent
    }
  }

  public mutating func untick(_ path: String) {
    guard state(of: path) != .off else { return }
    excluded = excluded.filter { !Self.contains(path, $0) }
    if ticked.removeValue(forKey: path) == nil { excluded.insert(path) }
  }

  /// Whether `path` or a folder above it is listed. Walks up instead of trying every ticked path,
  /// because every visible row asks this on each redraw.
  private static func isInside(_ path: String, _ isListed: (String) -> Bool) -> Bool {
    var path = path
    while !isListed(path) {
      let parent = (path as NSString).deletingLastPathComponent
      guard parent != path, !parent.isEmpty else { return false }
      path = parent
    }
    return true
  }

  static func contains(_ ancestor: String, _ path: String) -> Bool {
    path == ancestor || path.hasPrefix(ancestor + "/")
  }
}
