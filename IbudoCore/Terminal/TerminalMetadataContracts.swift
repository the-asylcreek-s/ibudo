import Foundation

public enum TerminalTitleSource: String, Sendable, Codable, Equatable {
  case userOverride = "user_override"
  case program
  case fallback
}

public struct TerminalTitleMetadata: Sendable, Codable, Equatable {
  public static let maxTitleCharacters = 160

  public var programTitle: String? {
    didSet {
      programTitle = Self.capped(programTitle)
    }
  }
  public var lastReportedTitle: String? {
    didSet {
      lastReportedTitle = Self.capped(lastReportedTitle)
    }
  }
  public var lastAcceptedAt: Date?

  public init(
    programTitle: String? = nil,
    lastReportedTitle: String? = nil,
    lastAcceptedAt: Date? = nil
  ) {
    self.programTitle = Self.capped(programTitle)
    self.lastReportedTitle = Self.capped(lastReportedTitle)
    self.lastAcceptedAt = lastAcceptedAt
  }

  private enum CodingKeys: String, CodingKey {
    case programTitle
    case lastReportedTitle
    case lastAcceptedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.programTitle = Self.capped(
      try container.decodeIfPresent(String.self, forKey: .programTitle))
    self.lastReportedTitle = Self.capped(
      try container.decodeIfPresent(String.self, forKey: .lastReportedTitle)
    )
    self.lastAcceptedAt = try container.decodeIfPresent(Date.self, forKey: .lastAcceptedAt)
  }

  private static func capped(_ title: String?) -> String? {
    title.map { String($0.prefix(maxTitleCharacters)) }
  }
}

public enum TerminalShellIntegrationStatus: String, Sendable, Codable, Equatable {
  case requested
  case injected
  case unavailable
  case disabled
}

public enum TerminalMetadataProgressState: String, Sendable, Codable, Equatable {
  case none
  case set
  case indeterminate
  case paused
  case error
}

public struct TerminalProgressMetadata: Sendable, Codable, Equatable {
  public var state: TerminalMetadataProgressState
  public var percent: Int?
  public var updatedAt: Date?

  public init(
    state: TerminalMetadataProgressState = .none,
    percent: Int? = nil,
    updatedAt: Date? = nil
  ) {
    self.state = state
    self.percent = percent.map { min(max($0, 0), 100) }
    self.updatedAt = updatedAt
  }
}

public struct TerminalNotificationMetadata: Sendable, Codable, Equatable {
  public static let maxSummaryCharacters = 200

  public var title: String?
  public var body: String?
  public var deliveredAt: Date?
  public var unreadCount: Int {
    didSet {
      unreadCount = max(0, unreadCount)
    }
  }

  public init(
    title: String? = nil,
    body: String? = nil,
    deliveredAt: Date? = nil,
    unreadCount: Int = 0
  ) {
    self.title = title
    self.body = body
    self.deliveredAt = deliveredAt
    self.unreadCount = max(0, unreadCount)
  }

  private enum CodingKeys: String, CodingKey {
    case title
    case body
    case deliveredAt
    case unreadCount
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      title: try container.decodeIfPresent(String.self, forKey: .title),
      body: try container.decodeIfPresent(String.self, forKey: .body),
      deliveredAt: try container.decodeIfPresent(Date.self, forKey: .deliveredAt),
      unreadCount: try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    )
  }
}

public struct TerminalMetadataSnapshot: Sendable, Codable, Equatable {
  public var requestedCWD: String
  public var reportedCWD: String?
  public var titleMetadata: TerminalTitleMetadata
  public var titleSource: TerminalTitleSource
  public var shellIntegrationStatus: TerminalShellIntegrationStatus

  public init(
    requestedCWD: String = "",
    reportedCWD: String? = nil,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    titleSource: TerminalTitleSource = .fallback,
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.titleMetadata = titleMetadata
    self.titleSource = titleSource
    self.shellIntegrationStatus = shellIntegrationStatus
  }

  public var effectiveCWD: String {
    reportedCWD ?? requestedCWD
  }
}
