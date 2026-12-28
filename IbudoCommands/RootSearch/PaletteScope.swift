import Foundation
import IbudoCore

/// What the palette can currently search; derived cheaply from the captured context.
public struct PaletteScopeFacts: Equatable, Sendable {
  public var hasRepository: Bool
  public var hasFileSource: Bool
  public var hasGitHubRepository: Bool
  public var remoteCount: Int
  /// Scopes whose data is still loading; they show "Loading…" instead of the empty text.
  public var loadingScopeIDs: Set<String>
  /// Why a scope's load did not produce data; shown instead of "Loading…".
  public var failedScopeReasons: [String: String] = [:]
  public var hasSnippets = false
  public var hasPrograms = false
  public var hasSSHProfiles = false
  public var hasTmux = false
  public var hasComments = false

  public init(
    hasRepository: Bool = false, hasFileSource: Bool = false, hasGitHubRepository: Bool = false,
    remoteCount: Int = 0, loadingScopeIDs: Set<String> = []
  ) {
    self.hasRepository = hasRepository
    self.hasFileSource = hasFileSource
    self.hasGitHubRepository = hasGitHubRepository
    self.remoteCount = remoteCount
    self.loadingScopeIDs = loadingScopeIDs
  }
}

/// Data a scope loads when it opens, because the rest of the app only loads it on demand.
public enum PaletteScopeLoad: Sendable {
  case pullRequests
  case gitHistory
}

/// A palette step that narrows the list to one existing row source.
/// Adding a scope is one entry in `PaletteScopes.all` plus its keymap action.
public struct PaletteScope: Sendable, Identifiable {
  public let id: String
  public let title: String
  public let symbol: String
  public let actionID: ActionID
  /// Row kinds this scope shows; the sources that produce them are the existing ones.
  public let kinds: Set<RootSearchResultKind>
  /// Narrows rows that share a kind with other scopes; nil accepts every row of `kinds`.
  public let refine: (@Sendable (RootSearchRow) -> Bool)?
  public let placeholder: String
  public let emptyText: String
  /// Shown instead of `emptyText` before anything is typed, for scopes that list nothing until then.
  public let emptyQueryText: String?
  /// Nil when the scope has data; otherwise why it has none.
  public let unavailableReason: @Sendable (PaletteScopeFacts) -> String?
  public let loads: PaletteScopeLoad?

  public init(
    id: String, title: String, symbol: String, actionID: ActionID,
    kinds: Set<RootSearchResultKind>, refine: (@Sendable (RootSearchRow) -> Bool)? = nil,
    placeholder: String, emptyText: String, emptyQueryText: String? = nil,
    unavailableReason: @escaping @Sendable (PaletteScopeFacts) -> String?,
    loads: PaletteScopeLoad? = nil
  ) {
    self.loads = loads
    self.id = id
    self.title = title
    self.symbol = symbol
    self.actionID = actionID
    self.kinds = kinds
    self.refine = refine
    self.placeholder = placeholder
    self.emptyText = emptyText
    self.emptyQueryText = emptyQueryText
    self.unavailableReason = unavailableReason
  }

  public func accepts(_ row: RootSearchRow) -> Bool {
    kinds.contains(row.kind) && (refine?(row) ?? true)
  }

  /// The empty list's text: the reason there is no data, else why loading failed, else "Loading…",
  /// else the scope's own empty text.
  public func emptyMessage(_ facts: PaletteScopeFacts, query: RootSearchQuery = "") -> String {
    if let reason = unavailableReason(facts) { return reason }
    if let failure = facts.failedScopeReasons[id] { return failure }
    if facts.loadingScopeIDs.contains(id) { return "Loading…" }
    return query.rawValue.isEmpty ? emptyQueryText ?? emptyText : emptyText
  }
}

public enum PaletteScopes {
  /// Registry order is the order of scope rows when several match.
  public static let all: [PaletteScope] = [
    PaletteScope(
      id: "files", title: "Files", symbol: "doc", actionID: "palette.scope.files",
      kinds: [.file], placeholder: "Search files…", emptyText: "No matching files",
      // Before typing it lists only files opened before, so an empty list is not a failed search.
      emptyQueryText: "Type to search files",
      unavailableReason: { $0.hasFileSource ? nil : "No folder to search" }),
    PaletteScope(
      id: "commands", title: "Commands", symbol: "command", actionID: "palette.scope.commands",
      kinds: [.action], refine: { !PaletteScopes.isWorkspaceRow($0) && !PaletteScopes.isTmuxRow($0) },
      placeholder: "Search commands…", emptyText: "No matching commands",
      unavailableReason: { _ in nil }),
    PaletteScope(
      id: "branches", title: "Branches", symbol: "arrow.triangle.branch",
      actionID: "palette.scope.branches", kinds: [.gitBranch],
      placeholder: "Search branches…", emptyText: "No matching branches",
      unavailableReason: { $0.hasRepository ? nil : "Not in a git repository" }),
    // Git scopes: rows come from the focused repository (the owner's, in a forwarded workspace).
    PaletteScope(
      id: "pull_requests", title: "Pull Requests", symbol: "arrow.triangle.pull",
      actionID: "palette.scope.pull_requests", kinds: [.pullRequest],
      placeholder: "Search pull requests…", emptyText: "No pull requests",
      unavailableReason: { $0.hasGitHubRepository ? nil : "Not in a GitHub repository" },
      loads: .pullRequests),
    PaletteScope(
      id: "stash", title: "Stash", symbol: "tray.full", actionID: "palette.scope.stash",
      kinds: [.gitStash], placeholder: "Search stashes…", emptyText: "No stashes",
      unavailableReason: { $0.hasRepository ? nil : "Not in a git repository" },
      loads: .gitHistory),
    PaletteScope(
      id: "history", title: "Git History", symbol: "clock.arrow.circlepath",
      actionID: "palette.scope.history", kinds: [.gitCommit], placeholder: "Search commits…",
      emptyText: "No commits", unavailableReason: { $0.hasRepository ? nil : "Not in a git repository" },
      loads: .gitHistory),
    PaletteScope(
      id: "remotes", title: "Remotes", symbol: "cloud", actionID: "palette.scope.remotes",
      kinds: [.gitRemote], placeholder: "Search remotes…", emptyText: "No matching remotes",
      unavailableReason: {
        !$0.hasRepository ? "Not in a git repository" : $0.remoteCount == 0 ? "No remotes configured" : nil
      }),
    PaletteScope(
      id: "snippets", title: "Snippets", symbol: "text.alignleft",
      actionID: "palette.scope.snippets", kinds: [.snippet],
      placeholder: "Search snippets…", emptyText: "No matching snippets",
      unavailableReason: { $0.hasSnippets ? nil : "No snippets yet" }),
    PaletteScope(
      id: "programs", title: "Programs", symbol: "play.rectangle",
      actionID: "palette.scope.programs", kinds: [.program],
      placeholder: "Search programs…", emptyText: "No matching programs",
      unavailableReason: { $0.hasPrograms ? nil : "No programs yet" }),
    PaletteScope(
      id: "ssh", title: "SSH", symbol: "network", actionID: "palette.scope.ssh", kinds: [.ssh],
      placeholder: "Search SSH profiles…", emptyText: "No matching SSH profiles",
      unavailableReason: { $0.hasSSHProfiles ? nil : "No SSH profiles" }),
    PaletteScope(
      id: "tmux", title: "tmux", symbol: "square.split.2x2", actionID: "palette.scope.tmux",
      kinds: [.action], refine: { PaletteScopes.isTmuxRow($0) },
      placeholder: "Search tmux sessions, windows and panes…", emptyText: "No matching tmux targets",
      unavailableReason: { $0.hasTmux ? nil : "No tmux session in this pane" }),
    PaletteScope(
      id: "workspaces", title: "Workspaces", symbol: "square.stack",
      actionID: "palette.scope.workspaces", kinds: [.action],
      refine: { PaletteScopes.isWorkspaceRow($0) },
      placeholder: "Search workspaces and servers…", emptyText: "No matching workspaces",
      unavailableReason: { _ in nil }),
    PaletteScope(
      id: "panes", title: "Panes", symbol: "rectangle.split.2x1", actionID: "palette.scope.panes",
      kinds: [.pane], placeholder: "Search open panes…", emptyText: "No matching panes",
      unavailableReason: { _ in nil }),
    PaletteScope(
      id: "comments", title: "Comments", symbol: "text.bubble",
      actionID: "palette.scope.comments", kinds: [.comment],
      placeholder: "Search comments…", emptyText: "No matching comments",
      unavailableReason: { $0.hasComments ? nil : "No comments in this tab" }),
  ]

  /// Switcher and server rows are `.action` rows told apart by what Enter runs.
  public static func isWorkspaceRow(_ row: RootSearchRow) -> Bool {
    ["workspace.select", "servers.turn_on", "servers.turn_off"].contains(row.primaryAction.actionID)
  }

  public static func isTmuxRow(_ row: RootSearchRow) -> Bool {
    row.primaryAction.actionID == RemoteToolActions.selectTmux
  }

  public static func scope(id: String) -> PaletteScope? {
    all.first { $0.id == id }
  }

  public static func scope(actionID: ActionID) -> PaletteScope? {
    all.first { $0.actionID == actionID }
  }

  public static func isScopeAction(_ actionID: ActionID) -> Bool {
    scope(actionID: actionID) != nil
  }

  /// Scope rows whose name starts with the query (two characters minimum), registry order.
  /// Scopes without data get no row. `facts` is read only when a name matches, so most keystrokes skip it.
  public static func rows(
    matching query: RootSearchQuery, facts: @autoclosure () -> PaletteScopeFacts
  ) -> [RootSearchRow] {
    let normalized = query.normalized
    guard normalized.count >= 2 else { return [] }
    let matches = all.filter { $0.title.lowercased().hasPrefix(normalized) }
    guard !matches.isEmpty else { return [] }
    let facts = facts()
    return matches.filter { $0.unavailableReason(facts) == nil }.map(row)
  }

  private static func row(_ scope: PaletteScope) -> RootSearchRow {
    RootSearchRow(
      id: "scope:\(scope.id)", kind: .scope, title: scope.title,
      subtitle: "Search only \(scope.title.lowercased())", category: "Scopes",
      typeLabel: RootSearchResultKind.scope.typeLabel, actionID: nil,
      primaryAction: RootSearchAction(
        title: "Search \(scope.title)", actionID: scope.actionID, enabled: true),
      secondaryActions: [])
  }
}

/// Generic enter / back state for palette steps. Knows nothing about what a scope searches.
public struct PaletteStepState: Equatable, Sendable {
  public private(set) var scopeID: String?
  public private(set) var openedByBinding = false
  private var restoredQuery = ""

  public init() {}

  public var scope: PaletteScope? { scopeID.flatMap(PaletteScopes.scope(id:)) }

  /// Esc backs out of a scope entered from the list; a binding-opened scope closes instead.
  public var escapeBacksOut: Bool { scopeID != nil && !openedByBinding }

  /// `query` is what the root list showed; back restores it. A binding has no root query.
  public mutating func enter(_ scope: PaletteScope, from query: String, byBinding: Bool = false) {
    scopeID = scope.id
    openedByBinding = byBinding
    restoredQuery = byBinding ? "" : query
  }

  /// Leaves the scope and returns the root query to show.
  public mutating func back() -> String {
    let query = restoredQuery
    self = PaletteStepState()
    return query
  }

  public mutating func reset() {
    self = PaletteStepState()
  }
}
