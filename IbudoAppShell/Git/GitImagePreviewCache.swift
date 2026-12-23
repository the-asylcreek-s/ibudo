import CoreGraphics
import Foundation
import IbudoCore
import ImageIO

enum GitImageThumbnail {
  /// Decodes at most `maxPixelSize` on the longest side so large images stay cheap to hold.
  static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return decode(source, maxPixelSize: maxPixelSize)
  }

  static func decode(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
    CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  }
}

/// A decoded preview: a bounded first frame, plus the encoded bytes when the image is animated.
struct GitPreviewImage: Sendable {
  let frame: CGImage
  let animation: Data?
  let version: GitImageVersion?

  static func decode(_ data: Data, version: GitImageVersion?) -> GitPreviewImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let frame = GitImageThumbnail.decode(source, maxPixelSize: 2_048)
    else { return nil }
    return GitPreviewImage(
      frame: frame, animation: AnimatedImageView.animates(source) ? data : nil, version: version)
  }

  var byteCount: Int { frame.bytesPerRow * frame.height + (animation?.count ?? 0) }
}

/// Images already opened in the Git panel or a Diff pane, so reopening one shows it at once.
/// Each server has its own: a forwarded repository's ID does not name its server, so two
/// Macs with a repository at the same path would share entries in a global cache.
@MainActor
public final class GitImagePreviewCache {
  struct Key: Hashable {
    let scope: String
    let repositoryID: GitRepositoryID
    let path: String
    let lane: DiffLaneIdentity?
  }

  private final class KeyObject: NSObject {
    let key: Key
    init(_ key: Key) { self.key = key }
    override var hash: Int { key.hashValue }
    override func isEqual(_ object: Any?) -> Bool { (object as? KeyObject)?.key == key }
  }

  private final class Entry {
    let image: GitPreviewImage
    init(_ image: GitPreviewImage) { self.image = image }
  }

  // NSCache also gives memory back under system pressure.
  private let entries = NSCache<KeyObject, Entry>()

  public init() { entries.totalCostLimit = 128 * 1_024 * 1_024 }

  subscript(key: Key) -> GitPreviewImage? {
    get { entries.object(forKey: KeyObject(key))?.image }
    set {
      guard let newValue else { return entries.removeObject(forKey: KeyObject(key)) }
      entries.setObject(Entry(newValue), forKey: KeyObject(key), cost: newValue.byteCount)
    }
  }
}

/// Where a diff's image previews come from.
public struct GitImagePreviewSource: Sendable {
  /// Reads the image a file's diff shows, unless the given version is still current.
  public typealias Read = @MainActor @Sendable (GitFocusedRepoContext, DiffFile, GitImageVersion?) async throws
    -> GitImagePreviewRead

  /// The diff the images belong to: one path shows different bytes in another commit.
  let scope: String
  /// Changes when shown images must be checked again although their diff is the same.
  let revision: String
  /// File changes the context does not carry.
  let contentChanges: GitContentChangeLog?
  let cache: GitImagePreviewCache
  let read: Read

  public init(scope: String, revision: String = "", contentChanges: GitContentChangeLog? = nil,
    cache: GitImagePreviewCache, read: @escaping Read) {
    self.scope = scope
    self.revision = revision
    self.contentChanges = contentChanges
    self.cache = cache
    self.read = read
  }

  func key(for file: DiffFile, in context: GitFocusedRepoContext) -> GitImagePreviewCache.Key {
    .init(scope: scope, repositoryID: context.repositoryID, path: file.displayPath, lane: file.lane)
  }
}
