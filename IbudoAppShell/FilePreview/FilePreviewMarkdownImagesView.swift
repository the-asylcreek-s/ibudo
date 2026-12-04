import AppKit
import SwiftUI

/// Loads an image that lives on the document's own host, given its absolute path there.
public typealias FilePreviewLinkedImageLoader = @MainActor @Sendable (String) async -> NSImage?

private struct FilePreviewLinkedImageLoaderKey: EnvironmentKey {
  static let defaultValue: FilePreviewLinkedImageLoader? = nil
}

extension EnvironmentValues {
  var filePreviewLinkedImageLoader: FilePreviewLinkedImageLoader? {
    get { self[FilePreviewLinkedImageLoaderKey.self] }
    set { self[FilePreviewLinkedImageLoaderKey.self] = newValue }
  }
}

struct FilePreviewMarkdownImagesView: View {
  let images: [FilePreviewRenderedMarkdownImage]

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      ForEach(Array(images.enumerated()), id: \.offset) { _, image in
        FilePreviewMarkdownImageView(image: image)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct FilePreviewMarkdownImageView: View {
  private enum LoadState {
    case loading
    case loaded(NSImage)
    case unavailable
  }

  let image: FilePreviewRenderedMarkdownImage
  @Environment(\.filePreviewLinkedImageLoader) private var linkedImageLoader
  @State private var state = LoadState.loading

  var body: some View {
    content
      .task(id: image.url) {
        guard let nsImage = await loadImage() else {
          state = .unavailable
          return
        }
        state = .loaded(nsImage)
      }
  }

  private func loadImage() async -> NSImage? {
    guard let url = image.url else { return nil }
    // Another host's images only load through its own session, never from this Mac.
    if FilePreviewMarkdownHostURL.isHostURL(url) {
      guard let path = FilePreviewMarkdownHostURL.path(from: url), let linkedImageLoader else {
        return nil
      }
      return await linkedImageLoader(path)
    }
    guard let data = await Self.data(from: url) else { return nil }
    return NSImage(data: data)
  }

  @ViewBuilder private var content: some View {
    switch state {
    case .loading:
      ProgressView()
        .controlSize(.small)
    case .loaded(let nsImage):
      Image(nsImage: nsImage)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        // Fit narrow panes, but never upscale past the image's natural size.
        .frame(maxWidth: nsImage.size.width)
        .accessibilityLabel(image.altText)
    case .unavailable:
      HStack(spacing: 6) {
        Image(systemName: "photo")
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(image.altText.isEmpty ? "Image unavailable" : "\(image.altText) — image unavailable")
          .font(IbudoTheme.swiftUIFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(RoundedRectangle(cornerRadius: 6).fill(AppChromeStyle.unavailableFill))
    }
  }

  private static func data(from url: URL) async -> Data? {
    guard let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else {
      return nil
    }
    return try? await URLSession.shared.data(from: url).0
  }
}
