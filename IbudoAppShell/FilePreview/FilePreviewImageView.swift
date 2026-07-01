import AppKit
import SwiftUI

public struct FilePreviewImageContent {
  public let image: NSImage?
  public let displayName: String

  public init(image: NSImage?, displayName: String) {
    self.image = image
    self.displayName = displayName
  }
}

public struct FilePreviewImageView: View {
  public let content: FilePreviewImageContent
  @State private var zoom = 1.0
  @State private var committedPan = CGSize.zero
  @GestureState private var activePan = CGSize.zero

  public init(content: FilePreviewImageContent) {
    self.content = content
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button("Actual") { setZoom(1) }
        Button("-") { setZoom(max(0.25, zoom - 0.25)) }
        Button("+") { setZoom(min(4, zoom + 0.25)) }
        Button("Reset") {
          setZoom(1)
        }
        Spacer(minLength: 0)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .padding(8)

      GeometryReader { proxy in
        FilePreviewImageViewport(size: proxy.size) {
          if let image = content.image {
            Image(nsImage: image)
              .resizable()
              .scaledToFit()
              .frame(width: proxy.size.width, height: proxy.size.height)
              .scaleEffect(zoom)
              .offset(currentPan)
          } else {
            Text(content.displayName)
              .font(AppChromeStyle.bodyFont(size: 12))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(width: proxy.size.width, height: proxy.size.height)
          }
        }
        .contentShape(Rectangle())
        .gesture(
          DragGesture()
            .updating($activePan) { value, state, _ in
              guard zoom > 1 else {
                return
              }
              state = value.translation
            }
            .onEnded { value in
              guard zoom > 1 else {
                committedPan = .zero
                return
              }
              committedPan = committedPan + value.translation
            }
        )
      }
    }
  }

  private var currentPan: CGSize {
    committedPan + activePan
  }

  private func setZoom(_ nextZoom: Double) {
    zoom = nextZoom
    if nextZoom <= 1 {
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
