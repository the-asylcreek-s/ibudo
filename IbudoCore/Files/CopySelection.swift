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
    guard ticked.keys.contains(where: { Self.contains($0, path) }),
      !excluded.contains(where: { Self.contains($0, path) })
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
    let isOwned = ticked.keys.contains { Self.contains($0, path) }
    excluded = excluded.filter { !Self.contains(path, $0) }
    guard isOwned else {
      ticked = ticked.filter { !Self.contains(path, $0.key) }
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

  static func contains(_ ancestor: String, _ path: String) -> Bool {
    path == ancestor || path.hasPrefix(ancestor + "/")
  }
}
