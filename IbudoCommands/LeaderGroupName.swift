/// Names a which-key group from the actions reachable under it.
public enum LeaderGroupName {
  /// The words the actions' titles start with, e.g. "Move Pane", falling back to their
  /// shared category, then to how many actions the group holds.
  public static func derived(from actions: [ActionDescriptor]) -> String {
    let titles = actions.map { $0.title.split(separator: " ").map(String.init) }
    var shared = titles.first ?? []
    for words in titles.dropFirst() {
      shared = Array(zip(shared, words).prefix { $0 == $1 }.map(\.0))
    }
    while let last = shared.last, trailingFillerWords.contains(last.lowercased()) {
      shared.removeLast()
    }
    if titles.count > 1, !shared.isEmpty { return shared.joined(separator: " ") }
    let categories = Set(actions.map(\.category))
    if categories.count == 1, let category = categories.first { return category.rawValue }
    return "\(actions.count) actions"
  }

  private static let trailingFillerWords: Set<String> = ["to", "in", "the", "a", "on", "for"]
}
