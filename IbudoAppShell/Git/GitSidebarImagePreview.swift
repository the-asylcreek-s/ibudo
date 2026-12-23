import IbudoCore
import SwiftUI

/// Shows the diff's version of a changed binary image in place of a text diff. An image opened before
/// appears from the cache at once and is read again only when its version changed.
struct GitSidebarImagePreview: View {
  let file: DiffFile
  let context: GitFocusedRepoContext
  let source: GitImagePreviewSource
  let width: CGFloat
  var maxHeight: CGFloat = 320
  var isActive = true
  @State private var loaded: Loaded?
  @State private var isOnScreen = true
  /// The content version a running read started from. A newer one waits for it to finish: a host
  /// that polls names every file each time, which would restart a slow read forever.
  @State private var readingVersion: Int?

  private struct Loaded {
    let key: GitImagePreviewCache.Key
    /// Nil when there is nothing to show.
    let image: GitPreviewImage?
  }

  private var key: GitImagePreviewCache.Key { source.key(for: file, in: context) }

  private var contentVersion: Int? {
    (source.contentChanges ?? context.contentChanges)?.lastChange(of: file.displayPath)
  }

  private var shown: Loaded? {
    if let loaded, loaded.key == key { return loaded }
    return source.cache[key].map { Loaded(key: key, image: $0) }
  }

  var body: some View {
    Group {
      if let image = shown?.image {
        let size = displaySize(image.frame, width: width - 24)
        picture(image)
          .frame(width: size.width, height: size.height)
          .background(AppChromeStyle.selectedTabFill)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12)
          .accessibilityElement()
          .accessibilityAddTraits(.isImage)
          .accessibilityLabel("Image preview of \(file.displayPath)")
          .onScrollVisibilityChange(threshold: 0.01) { isOnScreen = $0 }
      } else if shown != nil {
        Text(GitSidebarDiffFallback.binaryMessage)
          .font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(AppChromeStyle.secondaryText)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12)
      } else {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Loading image…").font(AppChromeStyle.bodyFont(size: 11))
          Spacer()
        }.padding(12)
      }
    }
    .task(id: LoadKey(file: file, scope: source.scope, sourceRevision: source.revision,
      revision: GitSidebarDiffRevision(context),
      contentVersion: readingVersion ?? contentVersion)) { await load() }
  }

  @ViewBuilder
  private func picture(_ image: GitPreviewImage) -> some View {
    if let animation = image.animation {
      AnimatedImageView(data: animation, firstFrame: image.frame, isActive: isActive && isOnScreen)
    } else {
      Image(decorative: image.frame, scale: 1).resizable().interpolation(.high)
    }
  }

  private func load() async {
    let key = key
    readingVersion = contentVersion
    // A cancelled read leaves the version to the one that replaced it.
    defer { if !Task.isCancelled { readingVersion = nil } }
    // A refresh keeps the previous image on screen until the new one decodes.
    let previous = shown?.image
    do {
      let image: GitPreviewImage?
      switch try await source.read(context, file, previous?.version) {
      case .unchanged:
        image = previous
      case .unavailable:
        image = nil
      case .loaded(let data, let version):
        image = await Task.detached(priority: .userInitiated) {
          GitPreviewImage.decode(data, version: version)
        }.value
      }
      guard !Task.isCancelled else { return }
      source.cache[key] = image
      loaded = Loaded(key: key, image: image)
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      loaded = Loaded(key: key, image: previous)
    }
  }

  private func displaySize(_ image: CGImage, width: CGFloat) -> CGSize {
    let natural = CGSize(width: max(1, image.width), height: max(1, image.height))
    let scale = min(1, max(1, width) / natural.width, maxHeight / natural.height)
    return CGSize(width: natural.width * scale, height: natural.height * scale)
  }

  private struct LoadKey: Equatable {
    let file: DiffFile
    let scope: String
    let sourceRevision: String
    let revision: GitSidebarDiffRevision
    let contentVersion: Int?
  }
}
