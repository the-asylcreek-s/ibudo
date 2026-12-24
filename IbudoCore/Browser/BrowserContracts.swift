import Foundation

/// The browser a web link opens in.
public enum WebLinkDestination: String, Codable, CaseIterable, Sendable {
  case systemBrowser = "system_browser"
  case embeddedBrowser = "embedded_browser"
}

public enum BrowserProfileIDValidationError: Error, Equatable, Sendable {
  case empty
  case tooLong
}

public struct BrowserProfileID: RawRepresentable, Codable, Hashable, Sendable {
  public static let maximumLength = 128
  public static let `default` = try! BrowserProfileID("default")

  public let rawValue: String

  public init(_ rawValue: String) throws {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !trimmed.isEmpty else {
      throw BrowserProfileIDValidationError.empty
    }

    guard trimmed.count <= Self.maximumLength else {
      throw BrowserProfileIDValidationError.tooLong
    }

    self.rawValue = trimmed
  }

  public init?(rawValue: String) {
    try? self.init(rawValue)
  }

  public init(from decoder: Decoder) throws {
    try self.init(String(from: decoder))
  }

  public func encode(to encoder: Encoder) throws {
    try rawValue.encode(to: encoder)
  }
}

public struct BrowserPaneError: Codable, Equatable, Sendable {
  public static let maximumCodeLength = 64
  public static let maximumMessageLength = 256

  public var code: String
  public var message: String

  public init(code: String, message: String) {
    self.code = Self.bounded(code, limit: Self.maximumCodeLength)
    self.message = Self.bounded(message, limit: Self.maximumMessageLength)
  }

  private enum CodingKeys: String, CodingKey {
    case code
    case message
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      code: try container.decode(String.self, forKey: .code),
      message: try container.decode(String.self, forKey: .message)
    )
  }

  private static func bounded(_ value: String, limit: Int) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(limit))
  }
}

public struct BrowserPaneContext: Codable, Equatable, Sendable {
  public static let maximumTitleLength = 256

  public var currentURL: URL?
  public var profileID: BrowserProfileID
  /// The SSH pane whose host the page's loopback URLs name. Fixed when the server creates the pane:
  /// it stays after that SSH pane closes, so the page never opens this Mac's own port.
  public var sshPaneID: PaneContentID?
  /// Names that host once the SSH pane is gone.
  public var sshLaunchIdentity: SSHPaneLaunchIdentity?
  public var title: String?
  public var lastCommittedURL: URL?
  public var isLoading: Bool
  public var estimatedProgress: Double
  public var canGoBack: Bool
  public var canGoForward: Bool
  public var lastError: BrowserPaneError?
  /// Ports the page calls that this Mac cannot forward to its host. Never saved or shared.
  public var portNotice: String?

  public init(
    currentURL: URL? = nil,
    profileID: BrowserProfileID = .default,
    sshPaneID: PaneContentID? = nil,
    sshLaunchIdentity: SSHPaneLaunchIdentity? = nil,
    title: String? = nil,
    lastCommittedURL: URL? = nil,
    isLoading: Bool = false,
    estimatedProgress: Double = 0,
    canGoBack: Bool = false,
    canGoForward: Bool = false,
    lastError: BrowserPaneError? = nil
  ) {
    self.currentURL = currentURL
    self.profileID = profileID
    self.sshPaneID = sshPaneID
    self.sshLaunchIdentity = sshLaunchIdentity
    self.title = Self.nonEmpty(title)
    self.lastCommittedURL = lastCommittedURL
    self.isLoading = isLoading
    self.estimatedProgress = Self.boundedProgress(estimatedProgress)
    self.canGoBack = canGoBack
    self.canGoForward = canGoForward
    self.lastError = lastError
  }

  private enum CodingKeys: String, CodingKey {
    case currentURL
    case profileID
    case sshPaneID
    case sshLaunchIdentity
    case title
    case lastCommittedURL
    case isLoading
    case estimatedProgress
    case canGoBack
    case canGoForward
    case lastError
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      currentURL: try container.decodeIfPresent(URL.self, forKey: .currentURL),
      profileID: try container.decodeIfPresent(BrowserProfileID.self, forKey: .profileID)
        ?? .default,
      sshPaneID: try container.decodeIfPresent(PaneContentID.self, forKey: .sshPaneID),
      sshLaunchIdentity: try container.decodeIfPresent(
        SSHPaneLaunchIdentity.self, forKey: .sshLaunchIdentity),
      title: try container.decodeIfPresent(String.self, forKey: .title),
      lastCommittedURL: try container.decodeIfPresent(URL.self, forKey: .lastCommittedURL),
      isLoading: try container.decodeIfPresent(Bool.self, forKey: .isLoading) ?? false,
      estimatedProgress: try container.decodeIfPresent(Double.self, forKey: .estimatedProgress)
        ?? 0,
      canGoBack: try container.decodeIfPresent(Bool.self, forKey: .canGoBack) ?? false,
      canGoForward: try container.decodeIfPresent(Bool.self, forKey: .canGoForward) ?? false,
      lastError: try container.decodeIfPresent(BrowserPaneError.self, forKey: .lastError)
    )
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }

    return String(trimmed.prefix(maximumTitleLength))
  }

  private static func boundedProgress(_ progress: Double) -> Double {
    guard progress.isFinite else {
      return 0
    }

    return min(max(progress, 0), 1)
  }
}

public enum BrowserPaneTitleResolver {
  public static func title(
    userTitleOverride: String?,
    context: BrowserPaneContext,
    fallbackPaneTitle: String
  ) -> String {
    if let userTitle = nonEmpty(userTitleOverride) {
      return userTitle
    }

    if let pageTitle = nonEmpty(context.title) {
      return pageTitle
    }

    if let host = nonEmpty(context.currentURL?.host(percentEncoded: false)) {
      return host
    }

    if let urlString = nonEmpty(context.currentURL?.absoluteString) {
      return urlString
    }

    return nonEmpty(fallbackPaneTitle) ?? "Browser"
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }

    return trimmed
  }
}
