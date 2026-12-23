import AppKit
import IbudoCore
import ImageIO
import SwiftUI

public struct FilePreviewImageContent {
  public let image: NSImage?
  public let displayName: String
  public let resourceLease: FilePreviewResourceLease?

  public init(image: NSImage?, displayName: String, resourceLease: FilePreviewResourceLease? = nil)
  {
    self.image = image
    self.displayName = displayName
    self.resourceLease = resourceLease
  }
}

public struct FilePreviewImageView: View {
  public let content: FilePreviewImageContent
  @State private var animation: AnimatedFile?
  @State private var zoom: CGFloat?
  @State private var viewportSize = CGSize.zero
  @State private var committedPan = CGSize.zero
  @GestureState private var activePan = CGSize.zero

  public init(content: FilePreviewImageContent) {
    self.content = content
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button { setZoom(1) } label: { Text("Actual").font(AppChromeStyle.bodyFont(size: 11)) }
        Button {
          setZoom(max(min(0.25, fitScale * 0.25), displayScale / 1.25))
        } label: {
          Text("-").font(AppChromeStyle.bodyFont(size: 11))
        }
        Button {
          setZoom(min(max(4, fitScale * 4), displayScale * 1.25))
        } label: {
          Text("+").font(AppChromeStyle.bodyFont(size: 11))
        }
        Button {
          zoom = nil
          committedPan = .zero
        } label: {
          Text("Reset").font(AppChromeStyle.bodyFont(size: 11))
        }
        Spacer(minLength: 0)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .padding(8)

      GeometryReader { proxy in
        FilePreviewImageViewport(size: proxy.size) {
          if let image = content.image {
            picture(image)
              .frame(
                width: image.size.width * displayScale,
                height: image.size.height * displayScale
              )
              .offset(canPan ? currentPan : .zero)
              .chromeAnimation(value: zoom)
              .chromeAnimation(value: committedPan)
          } else {
            Text(content.displayName)
              .font(AppChromeStyle.bodyFont(size: 12))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(width: proxy.size.width, height: proxy.size.height)
          }
        }
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          viewportSize = $0
        }
        .contentShape(Rectangle())
        .gesture(
          DragGesture()
            .updating($activePan) { value, state, _ in
              guard canPan else {
                return
              }
              state = value.translation
            }
            .onEnded { value in
              guard canPan else {
                committedPan = .zero
                return
              }
              committedPan = committedPan + value.translation
            }
        )
      }
    }
    // A refresh reuses the file's URL, so the decoded image identifies its content.
    .task(id: content.image.map(ObjectIdentifier.init)) { await loadAnimation() }
  }

  private struct AnimatedFile {
    let image: NSImage
    let data: Data
    let firstFrame: CGImage
  }

  @ViewBuilder
  private func picture(_ image: NSImage) -> some View {
    if let animation, animation.image === image {
      AnimatedImageView(data: animation.data, firstFrame: animation.firstFrame)
    } else {
      Image(nsImage: image).resizable()
    }
  }

  /// The preview decodes a still image; an animated file is read again for its frames.
  private func loadAnimation() async {
    guard let image = content.image, let url = content.resourceLease?.url else { return }
    let loaded = await Task.detached(priority: .userInitiated) { () -> (Data, CGImage)? in
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), AnimatedImageView.animates(source),
        let firstFrame = CGImageSourceCreateImageAtIndex(source, 0, nil), let data = try? Data(contentsOf: url)
      else { return nil }
      return (data, firstFrame)
    }.value
    guard !Task.isCancelled else { return }
    animation = loaded.map { AnimatedFile(image: image, data: $0.0, firstFrame: $0.1) }
  }

  private var currentPan: CGSize {
    committedPan + activePan
  }

  private var fitScale: CGFloat {
    guard let size = content.image?.size, size.width > 0, size.height > 0,
      viewportSize.width > 0, viewportSize.height > 0
    else { return 1 }
    return min(viewportSize.width / size.width, viewportSize.height / size.height)
  }

  private var displayScale: CGFloat { zoom ?? fitScale }

  private var canPan: Bool {
    displayScale > fitScale
  }

  private func setZoom(_ nextZoom: CGFloat) {
    zoom = nextZoom
    if nextZoom <= fitScale {
      committedPan = .zero
    }
  }
}

private func + (lhs: CGSize, rhs: CGSize) -> CGSize {
  CGSize(width: lhs.width + rhs.width, height: lhs.height + rhs.height)
}

struct FilePreviewImageViewport<Content: View>: View {
  let size: CGSize
  @ViewBuilder var content: () -> Content

  var body: some View {
    ZStack {
      content()
        .allowsHitTesting(false)
    }
    .frame(width: size.width, height: size.height)
    .clipped()
  }
}
