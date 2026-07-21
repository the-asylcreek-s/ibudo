import IbudoCore

public enum ChangesPaneViewState: Equatable {
  case loading
  case clean
  case ready
  case refreshing
  case pending
  case unavailable
  case failure
  case degraded

  public var statusText: String {
    switch self {
    case .loading: "Loading changes…"
    case .clean: "No changes"
    case .ready: "Changes ready"
    case .refreshing: "Refreshing changes…"
    case .pending: "Updating file…"
    case .unavailable: "Repository unavailable"
    case .failure: "Refresh failed"
    case .degraded: "Renderer degraded"
    }
  }

  public var showsRetry: Bool {
    self == .unavailable || self == .failure || self == .degraded
  }

  public var showsProgress: Bool {
    self == .loading || self == .refreshing || self == .pending
  }
}

public struct ChangesPaneViewModel: Equatable {
  public let repositoryLabel: String
  public let selectedMode: ChangesPaneDiffMode
  public let isFileRailVisible: Bool
  public let state: ChangesPaneViewState
  public let failureMessage: String?

  public init(
    repositoryLabel: String,
    selectedMode: ChangesPaneDiffMode,
    isFileRailVisible: Bool,
    state: ChangesPaneViewState,
    failureMessage: String?
  ) {
    self.repositoryLabel = repositoryLabel
    self.selectedMode = selectedMode
    self.isFileRailVisible = isFileRailVisible
    self.state = state
    self.failureMessage = failureMessage
  }

  public var availableModes: [ChangesPaneDiffMode] { ChangesPaneDiffMode.allCases }
  public var canRefresh: Bool { state != .loading && state != .pending }
  public var fileRailToggleLabel: String { isFileRailVisible ? "Hide Files" : "Show Files" }
}
