public enum TerminalLastPaneExitPolicy: String, Sendable, Codable, Equatable {
  case newTerminal = "new_terminal"
  case closeWorkspaceTab = "close_workspace_tab"

  public static let `default`: Self = .newTerminal
}

/// Where a new pane or workspace tab opens. The owner publishes it; the server places the item.
public enum NewItemPosition: String, Sendable, Codable, Equatable, CaseIterable {
  case afterCurrent = "after_current"
  case end

  public static let `default`: Self = .end
}

public struct TerminalPaneContext: Sendable, Codable, Equatable {
  public var requestedCWD: String
  public var reportedCWD: String?
  public var titleMetadata: TerminalTitleMetadata
  public var shellIntegrationStatus: TerminalShellIntegrationStatus
  public var environmentOverrides: [String: String]
  public var terminalProfileID: String?
  public var startupIntent: TerminalStartupIntent

  public init(
    requestedCWD: String,
    reportedCWD: String? = nil,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested,
    environmentOverrides: [String: String] = [:],
    terminalProfileID: String? = nil,
    startupIntent: TerminalStartupIntent = .localShell
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.titleMetadata = titleMetadata
    self.shellIntegrationStatus = shellIntegrationStatus
    self.environmentOverrides = environmentOverrides
    self.terminalProfileID = terminalProfileID
    self.startupIntent = startupIntent
  }

  private enum CodingKeys: String, CodingKey {
    case requestedCWD
    case reportedCWD
    case titleMetadata
    case shellIntegrationStatus
    case environmentOverrides
    case terminalProfileID
    case startupIntent
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.requestedCWD = try container.decode(String.self, forKey: .requestedCWD)
    self.reportedCWD = try container.decodeIfPresent(String.self, forKey: .reportedCWD)
    self.titleMetadata =
      try container.decodeIfPresent(TerminalTitleMetadata.self, forKey: .titleMetadata)
      ?? TerminalTitleMetadata()
    self.shellIntegrationStatus =
      try container.decodeIfPresent(
        TerminalShellIntegrationStatus.self,
        forKey: .shellIntegrationStatus
      ) ?? .requested
    self.environmentOverrides =
      try container.decodeIfPresent([String: String].self, forKey: .environmentOverrides) ?? [:]
    self.terminalProfileID = try container.decodeIfPresent(String.self, forKey: .terminalProfileID)
    self.startupIntent =
      try container.decodeIfPresent(TerminalStartupIntent.self, forKey: .startupIntent)
      ?? .localShell
  }

  public var effectiveCWD: String {
    reportedCWD ?? requestedCWD
  }

  public var metadataSnapshot: TerminalMetadataSnapshot {
    TerminalMetadataSnapshot(
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      titleMetadata: titleMetadata,
      titleSource: titleMetadata.programTitle == nil ? .fallback : .program,
      shellIntegrationStatus: shellIntegrationStatus
    )
  }
}

public enum TerminalStartupIntent: String, Sendable, Codable, Equatable {
  case localShell = "local_shell"
}
