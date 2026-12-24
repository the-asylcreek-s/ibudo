import AppKit
import IbudoCore
import SwiftUI

public struct GitAuthorAvatarProvider: Sendable {
  public var load:
    @MainActor @Sendable (
      GitFocusedRepoContext, [GitAuthorAvatarSource]
    ) async -> GitAuthorAvatarResult

  public init(
    load:
      @escaping @MainActor @Sendable (
        GitFocusedRepoContext, [GitAuthorAvatarSource]
      ) async -> GitAuthorAvatarResult
  ) { self.load = load }

  public static let unavailable = Self { _, _ in .empty }
}

/// `git.show_author_photos`, read by every open Git panel.
@MainActor
@Observable
public final class GitAuthorPhotosPreference {
  public static let shared = GitAuthorPhotosPreference()
  public private(set) var showsAuthorPhotos = true

  private init() {}

  public func apply(showsAuthorPhotos: Bool) {
    guard self.showsAuthorPhotos != showsAuthorPhotos else { return }
    self.showsAuthorPhotos = showsAuthorPhotos
  }
}

private struct GitAuthorAvatarProviderKey: EnvironmentKey {
  static let defaultValue = GitAuthorAvatarProvider.unavailable
}
private struct GitAuthorAvatarImagesKey: EnvironmentKey {
  static let defaultValue: [GitAuthorAvatarSource: NSImage] = [:]
}

extension EnvironmentValues {
  public var gitAuthorAvatarProvider: GitAuthorAvatarProvider {
    get { self[GitAuthorAvatarProviderKey.self] }
    set { self[GitAuthorAvatarProviderKey.self] = newValue }
  }
  var gitAuthorAvatarImages: [GitAuthorAvatarSource: NSImage] {
    get { self[GitAuthorAvatarImagesKey.self] }
    set { self[GitAuthorAvatarImagesKey.self] = newValue }
  }
}

struct GitAuthorAvatar: View {
  let name: String
  let source: GitAuthorAvatarSource?
  var size: CGFloat = 16
  @Environment(\.gitAuthorAvatarImages) private var images

  var body: some View {
    Group {
      if let source, let image = images[source] {
        Image(nsImage: image).resizable().scaledToFill()
      } else {
        Text(initials.isEmpty ? "?" : initials)
          .font(AppChromeStyle.labelFont(size: size * 0.42, weight: .semibold))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(AppChromeStyle.selectedTabFill)
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }

  private var initials: String {
    String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)).uppercased()
  }

  static func decodeAll(_ data: [GitAuthorAvatarSource: Data]) async -> [GitAuthorAvatarSource: NSImage] {
    let decoded = await Task.detached(priority: .utility) {
      data.compactMapValues { GitImageThumbnail.decode($0, maxPixelSize: 64) }
    }.value
    return decoded.mapValues {
      NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
    }
  }
}

struct GitPanelAvatarRequest: Equatable {
  let context: GitFocusedRepoContext?
  let sources: [GitAuthorAvatarSource]

  var identity: GitPanelAvatarIdentity? { context.map(GitPanelAvatarIdentity.init) }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.identity == rhs.identity && lhs.sources == rhs.sources
  }
}

struct GitPanelAvatarIdentity: Equatable {
  let repository: GitRepositoryID
  let tab: WorkspaceTabID
  let pane: PaneContentID
  let generation: Int
  let providerGeneration: UInt64?

  init(_ context: GitFocusedRepoContext) {
    repository = context.repositoryID
    tab = context.workspaceTabID
    pane = context.sourcePaneContentID
    generation = context.contextGeneration
    providerGeneration = context.terminalProviderGeneration
  }
}
