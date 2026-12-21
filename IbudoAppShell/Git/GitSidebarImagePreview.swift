import AppKit
import IbudoCore
import ImageIO
import SwiftUI

enum GitImageThumbnail {
  /// Decodes at most `maxPixelSize` on the longest side so large images stay cheap to hold.
  static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  }
}

/// Shows the lane's version of a changed binary image in place of a text diff.
struct GitSidebarImagePreview: View {
  let file: DiffFile
  let lane: DiffLaneIdentity
  let context: GitFocusedRepoContext
  let provider: GitSidebarDiffProvider
  let width: CGFloat
  var maxHeight: CGFloat = 320
  var maxPixelSize = 1_024
  @State private var image: CGImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image {
        let size = displaySize(image, width: width - 24)
        Image(decorative: image, scale: 1)
          .resizable().interpolation(.high)
          .frame(width: size.width, height: size.height)
          .background(AppChromeStyle.selectedTabFill)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12)
          .accessibilityLabel("Image preview of \(file.displayPath)")
      } else if failed {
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
    .task(id: LoadKey(file: file, lane: lane, revision: GitSidebarDiffRevision(context),
      contentVersion: context.contentChanges?.lastChange(of: file.displayPath))) { await load() }
  }

  private func load() async {
    guard let read = provider.imageData, let path = RepositoryRelativePath(rawValue: file.displayPath) else {
      failed = true
      return
    }
    // A refresh keeps the previous image on screen until the new one decodes.
    do {
      let data = try await read(context, path, lane)
      let pixelSize = maxPixelSize
      let decoded = await Task.detached(priority: .userInitiated) {
        GitImageThumbnail.decode(data, maxPixelSize: pixelSize)
      }.value
      guard !Task.isCancelled else { return }
      image = decoded
      failed = decoded == nil
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      image = nil
      failed = true
    }
  }

  private func displaySize(_ image: CGImage, width: CGFloat) -> CGSize {
    let natural = CGSize(width: max(1, image.width), height: max(1, image.height))
    let scale = min(1, max(1, width) / natural.width, maxHeight / natural.height)
    return CGSize(width: natural.width * scale, height: natural.height * scale)
  }

  private struct LoadKey: Equatable {
    let file: DiffFile
    let lane: DiffLaneIdentity
    let revision: GitSidebarDiffRevision
    let contentVersion: Int?
  }
}
