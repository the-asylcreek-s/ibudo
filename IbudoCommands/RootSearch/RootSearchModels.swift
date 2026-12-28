import Foundation
import IbudoCore

public struct RootSearchContext: Equatable, Sendable {
  public let capturedActionContext: ActionContextSnapshot
  public let activeContexts: [ActionContext]
  public let paletteOpen: Bool

  public init(
    capturedActionContext: ActionContextSnapshot,
    activeContexts: [ActionContext],
    paletteOpen: Bool
  ) {
    self.capturedActionContext = capturedActionContext
    self.activeContexts = activeContexts
    self.paletteOpen = paletteOpen
  }

  public static let empty = RootSearchContext(
    capturedActionContext: ActionContextSnapshot(),
    activeContexts: [],
    paletteOpen: false
  )
}

public struct RootSearchQuery: Equatable, Sendable, ExpressibleByStringLiteral {
  /// The typed text without leading or trailing whitespace; the text field itself keeps them.
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public init(stringLiteral value: String) {
    self.init(value)
  }

  public var normalized: String { rawValue.lowercased() }
}

public enum RootSearchResultKind: Equatable, Sendable {
  case action
  case snippet
  case program
  case file
  case ssh
  case pane
  case gitBranch
  case pullRequest
  case gitStash
  case gitCommit
  case gitRemote
  case recentLocation
  case diagnostic
  case comment
  case scope

  public var typeLabel: String {
    switch self {
    case .scope:
      "Scope"
    case .action:
      "Command"
    case .snippet:
      "Snippet"
    case .program:
      "Program"
    case .file:
      "File"
    case .ssh:
      "SSH"
    case .pane:
      "Pane"
    case .gitBranch:
      "Branch"
    case .pullRequest:
      "Pull Request"
    case .gitStash:
      "Stash"
    case .gitCommit:
      "Commit"
    case .gitRemote:
      "Remote"
    case .recentLocation:
      "Recent"
    case .diagnostic:
      "Diagnostic"
    case .comment:
      "Comment"
    }
  }
}

public struct RootSearchAction: Equatable, Sendable {
  public let title: String
  public let actionID: ActionID?
  public let payload: [String: ActionPayload]?
  public let enabled: Bool
  /// Why a disabled action cannot run; shown as palette feedback instead of dispatching.
  public let unavailableReason: String?

  public init(
    title: String,
    actionID: ActionID?,
    payload: [String: ActionPayload]? = nil,
    enabled: Bool,
    unavailableReason: String? = nil
  ) {
    self.title = title
    self.actionID = actionID
    self.payload = payload
    self.enabled = enabled
    self.unavailableReason = unavailableReason
  }

  /// An action disabled by a refusal keeps the refusal's reason.
  public init(
    title: String, actionID: ActionID, payload: [String: ActionPayload]? = nil,
    refusal: ActionUnavailable?
  ) {
    self.init(
      title: title, actionID: actionID, payload: payload, enabled: refusal == nil,
      unavailableReason: refusal?.reason)
  }

  /// Keeps the dispatcher's refusal reason instead of reducing availability to a flag.
  public init(
    title: String,
    actionID: ActionID,
    payload: [String: ActionPayload]? = nil,
    availability: ActionAvailability
  ) {
    switch availability {
    case .available:
      self.init(title: title, actionID: actionID, payload: payload, enabled: true)
    case .unavailable(let unavailable):
      self.init(
        title: title, actionID: actionID, payload: payload, enabled: false,
        unavailableReason: unavailable.reason)
    case .hidden:
      // Hidden means the action does not apply here, so it stays out of the ⌘K list.
      self.init(title: title, actionID: actionID, payload: payload, enabled: false)
    }
  }

  /// Whether the actions list (⌘K) shows this action: runnable, or disabled with a reason to read.
  public var isListed: Bool { actionID != nil && (enabled || unavailableReason != nil) }
}

public struct RootSearchMatchRange: Equatable, Sendable {
  public let location: Int
  public let length: Int

  public init(location: Int, length: Int) {
    self.location = location
    self.length = length
  }
}

public struct RootSearchRow: Equatable, Identifiable, Sendable {
  public let id: String
  public let kind: RootSearchResultKind
  public private(set) var usageID: ActionID
  public let title: String
  public let subtitle: String?
  public let category: String
  public let typeLabel: String
  public let actionID: ActionID?
  public let context: ActionContext
  public let shortcut: ShortcutDisplay?
  /// Set by command sources; the row view uses it for the icon and hides the subtitle.
  public let actionCategory: ActionCategory?
  /// Set by pane rows; the row view uses it for the icon.
  public let paneKind: PaneKind?
  public let primaryAction: RootSearchAction
  public let secondaryActions: [RootSearchAction]
  public let score: Int
  public let matchedRanges: [RootSearchMatchRange]
  /// Matches inside `subtitle`; set only on rows the engine returns.
  public let subtitleRanges: [RootSearchMatchRange]
  let searchableTitle: String
  let searchableActionID: String
  let searchableHaystack: String
  let searchableGroups: [String]
  /// Lowercased once at creation; only file rows, whose path subtitle is matched per keystroke, carry it.
  let searchableSubtitle: String?

  public init(
    id: String,
    kind: RootSearchResultKind,
    title: String,
    subtitle: String?,
    category: String,
    typeLabel: String,
    actionID: ActionID?,
    context: ActionContext = .workspace,
    shortcut: ShortcutDisplay? = nil,
    primaryAction: RootSearchAction,
    secondaryActions: [RootSearchAction],
    score: Int = 0,
    matchedRanges: [RootSearchMatchRange] = [],
    subtitleRanges: [RootSearchMatchRange] = [],
    searchableText: String? = nil,
    usageID: ActionID? = nil,
    actionCategory: ActionCategory? = nil,
    paneKind: PaneKind? = nil
  ) {
    let searchableTitle = title.lowercased()
    // Command rows hide their subtitle, the action category; it only groups them, below titles.
    let hiddenCategory = actionCategory == nil ? nil : subtitle
    let searchableActionID = actionID?.rawValue.lowercased() ?? ""
    let lowercasedSubtitle = subtitle?.lowercased()
    // The action ID is left out: it is hidden, and only an exact or prefix ID match counts.
    // A pane's subtitle also shows "Current pane" and numbered tab names, so its source says what
    // to search instead.
    let searchableHaystack = [
      searchableTitle,
      hiddenCategory == nil && kind != .pane ? lowercasedSubtitle : nil,
      searchableText?.lowercased(),
    ]
    .compactMap { $0 }
    .joined(separator: " ")
    self.init(
      id: id,
      kind: kind,
      title: title,
      subtitle: subtitle,
      category: category,
      typeLabel: typeLabel,
      actionID: actionID,
      context: context,
      shortcut: shortcut,
      primaryAction: primaryAction,
      secondaryActions: secondaryActions,
      score: score,
      matchedRanges: matchedRanges,
      subtitleRanges: subtitleRanges,
      searchableTitle: searchableTitle,
      searchableActionID: searchableActionID,
      searchableHaystack: searchableHaystack,
      // File rows are ranked by path; a "file" group word would match every candidate.
      searchableGroups: kind == .file
        ? [] : Self.searchableGroups(labels: [typeLabel, category, hiddenCategory].compactMap { $0 }),
      searchableSubtitle: kind == .file ? lowercasedSubtitle : nil,
      usageID: usageID ?? actionID ?? Self.itemUsageID(id),
      actionCategory: actionCategory,
      paneKind: paneKind
    )
  }

  /// Full labels plus their words, so "File Preview" matches `file prev` and `preview`.
  /// Every command row carries "Command" and "Navigation"; matching them would list all commands.
  private static func searchableGroups(labels: [String]) -> [String] {
    var groups: [String] = []
    for label in labels.map({ $0.lowercased() })
    where label != "command" && label != "navigation" {
      let words = label.split { !$0.isLetter && !$0.isNumber }.map(String.init)
      for group in [label] + words where !groups.contains(group) {
        groups.append(group)
      }
    }
    return groups
  }

  private init(
    id: String,
    kind: RootSearchResultKind,
    title: String,
    subtitle: String?,
    category: String,
    typeLabel: String,
    actionID: ActionID?,
    context: ActionContext,
    shortcut: ShortcutDisplay?,
    primaryAction: RootSearchAction,
    secondaryActions: [RootSearchAction],
    score: Int,
    matchedRanges: [RootSearchMatchRange],
    subtitleRanges: [RootSearchMatchRange],
    searchableTitle: String,
    searchableActionID: String,
    searchableHaystack: String,
    searchableGroups: [String],
    searchableSubtitle: String?,
    usageID: ActionID,
    actionCategory: ActionCategory?,
    paneKind: PaneKind?
  ) {
    self.id = id
    self.usageID = usageID
    self.kind = kind
    self.title = title
    self.subtitle = subtitle
    self.category = category
    self.typeLabel = typeLabel
    self.actionID = actionID
    self.context = context
    self.shortcut = shortcut
    self.actionCategory = actionCategory
    self.paneKind = paneKind
    self.primaryAction = primaryAction
    self.secondaryActions = secondaryActions
    self.score = score
    self.matchedRanges = matchedRanges
    self.subtitleRanges = subtitleRanges
    self.searchableTitle = searchableTitle
    self.searchableActionID = searchableActionID
    self.searchableHaystack = searchableHaystack
    self.searchableGroups = searchableGroups
    self.searchableSubtitle = searchableSubtitle
  }

  // Length prefixes keep scope and item components unambiguous.
  public static func itemUsageID(_ components: String...) -> ActionID {
    ActionID("palette-item:" + components.map { "\($0.utf8.count):\($0)" }.joined())
  }

  /// One ID per file, so an open buffer and the indexed row of the same file are one row. A palette
  /// searches one file space at a time (local, one forwarded server or one SSH pane), so the path alone
  /// is unambiguous.
  public static func fileRowID(path: String) -> String { "file:" + comparableFilePath(path) }

  public static func comparableFilePath(_ path: String) -> String {
    // These macOS aliases may exist only on the owner. Compare without consulting the viewer's disk.
    let aliases = ["/private/tmp", "/private/var", "/private/etc"]
    guard aliases.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return path }
    return String(path.dropFirst("/private".count))
  }

  public static func usageScope(for endpoint: GitRepositoryEndpoint) -> String {
    switch endpoint {
    case .local: "local"
    case .ssh(.profile(let id, _, let snapshot)):
      itemUsageID(
        "ssh", id.uuidString, snapshot.address, snapshot.username ?? "",
        String(snapshot.port ?? 22)
      ).rawValue
    }
  }

  private static let itemUsagePrefix = "palette-item:"

  /// The start of every item usage ID scoped to `owner`.
  private static func ownerUsagePrefix(_ owner: String) -> String {
    itemUsageID("owner", owner).rawValue
  }

  /// Item usage IDs carry no server, so two servers with the same path or branch would share a score.
  /// Local rows (nil owner) keep their IDs, so history recorded before servers were told apart still counts.
  /// Scoping again is a no-op, so rows that were already scoped pass through unchanged.
  public static func scopedUsageID(_ id: ActionID, toOwner owner: String?) -> ActionID {
    guard let owner, isItemUsageID(id), !isOwnerScopedUsageID(id) else { return id }
    return ActionID(ownerUsagePrefix(owner) + id.rawValue.dropFirst(itemUsagePrefix.count))
  }

  /// The ID `scopedUsageID` was made from; nil when `id` is not scoped to `owner`.
  public static func unscopedUsageID(_ id: ActionID, fromOwner owner: String) -> ActionID? {
    let prefix = ownerUsagePrefix(owner)
    guard id.rawValue.hasPrefix(prefix) else { return nil }
    return ActionID(itemUsagePrefix + id.rawValue.dropFirst(prefix.count))
  }

  public static func isItemUsageID(_ id: ActionID) -> Bool { id.rawValue.hasPrefix(itemUsagePrefix) }

  public static func isOwnerScopedUsageID(_ id: ActionID) -> Bool {
    id.rawValue.hasPrefix(itemUsageID("owner").rawValue)
  }

  public func scopingUsage(toOwner owner: String?) -> RootSearchRow {
    var copy = self
    copy.usageID = Self.scopedUsageID(usageID, toOwner: owner)
    return copy
  }

  /// A row rebuilt from live state keeps the usage identity of the candidate it replaces.
  public func keepingUsage(of candidate: RootSearchRow) -> RootSearchRow {
    var copy = self
    copy.usageID = candidate.usageID
    return copy
  }

  /// Keeps the row's subtitle ranges unless new ones are given.
  public func scored(
    _ score: Int, matchedRanges: [RootSearchMatchRange], subtitleRanges: [RootSearchMatchRange]? = nil
  ) -> RootSearchRow {
    RootSearchRow(
      id: id,
      kind: kind,
      title: title,
      subtitle: subtitle,
      category: category,
      typeLabel: typeLabel,
      actionID: actionID,
      context: context,
      shortcut: shortcut,
      primaryAction: primaryAction,
      secondaryActions: secondaryActions,
      score: score,
      matchedRanges: matchedRanges,
      subtitleRanges: subtitleRanges ?? self.subtitleRanges,
      searchableTitle: searchableTitle,
      searchableActionID: searchableActionID,
      searchableHaystack: searchableHaystack,
      searchableGroups: searchableGroups,
      searchableSubtitle: searchableSubtitle,
      usageID: usageID,
      actionCategory: actionCategory,
      paneKind: paneKind
    )
  }
}

public struct RootSearchSection: Equatable, Sendable {
  public let title: String
  public let rows: [RootSearchRow]
  public let note: String?
  /// Shown in the list body when no rows are shown at all; unlike `note` it is not an alert.
  public let emptyMessage: String?

  public init(
    title: String, rows: [RootSearchRow], note: String? = nil, emptyMessage: String? = nil
  ) {
    self.title = title
    self.rows = rows
    self.note = note
    self.emptyMessage = emptyMessage
  }

  public func scopingUsage(toOwner owner: String?) -> RootSearchSection {
    RootSearchSection(
      title: title, rows: rows.scopingUsage(toOwner: owner), note: note, emptyMessage: emptyMessage)
  }
}

extension Array where Element == RootSearchRow {
  /// Rows owned by a server, so their scores and recorded use stay per server.
  public func scopingUsage(toOwner owner: String?) -> [RootSearchRow] {
    owner == nil ? self : map { $0.scopingUsage(toOwner: owner) }
  }
}

public struct RootSearchResult: Equatable, Sendable {
  public let sections: [RootSearchSection]

  public init(sections: [RootSearchSection]) {
    self.sections = sections
  }
}
