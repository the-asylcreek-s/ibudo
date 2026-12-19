import Foundation

public enum GitAuthorAvatarSource: Hashable, Sendable {
  case commit(String, email: String? = nil)
  case image(host: String, url: URL)
}

/// The avatars found for a request, and the sources that failed for a reason that may pass.
public struct GitAuthorAvatarResult: Sendable {
  public let images: [GitAuthorAvatarSource: Data]
  public let retryable: Set<GitAuthorAvatarSource>

  public init(
    images: [GitAuthorAvatarSource: Data] = [:], retryable: Set<GitAuthorAvatarSource> = []
  ) {
    self.images = images
    self.retryable = retryable
  }

  public static let empty = Self()
}

public struct GitHubAuthor: Codable, Equatable, Sendable {
  public let login: String
  public let avatarURL: URL?

  public init(login: String, avatarURL: URL? = nil) {
    self.login = String(login.prefix(100))
    self.avatarURL = avatarURL
  }
}

/// Avatar requests never carry API credentials and only reach the provider's image hosts.
public enum GitHubAvatarURL {
  public static func isAllowed(_ url: URL, host: String) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443, url.fragment == nil,
      url.absoluteString.utf8.count <= 4096, let destination = url.host,
      !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    else { return false }
    if host == "github.com" { return destination == "avatars.githubusercontent.com" }
    if host.hasSuffix(".ghe.com"), destination == "avatars.\(host)" { return true }
    return destination == host && url.path.hasPrefix("/avatars/")
  }
}
