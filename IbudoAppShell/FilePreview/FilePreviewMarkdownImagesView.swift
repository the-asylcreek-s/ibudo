import AppKit
import SwiftUI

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
  @State private var state = LoadState.loading

  var body: some View {
    content
      .task(id: image.url) {
        guard let url = image.url, let data = await Self.data(from: url),
          let nsImage = NSImage(data: data)
        else {
          state = .unavailable
          return
        }
        state = .loaded(nsImage)
      }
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
    try? await URLSession.shared.data(from: url).0
  }
}
