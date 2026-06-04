import IbudoCore

public struct ShortcutContextGraph: Equatable, Sendable {
  public static let dayOne = ShortcutContextGraph()

  public init() {}

  public func overlaps(_ left: KeymapContext, _ right: KeymapContext) -> Bool {
    left == right || left == .workspace || right == .workspace
      || left == .workspaceTab || right == .workspaceTab
  }
}
