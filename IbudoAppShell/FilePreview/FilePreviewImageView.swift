import AppKit
import IbudoCore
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
            Image(nsImage: image)
              .resizable()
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
