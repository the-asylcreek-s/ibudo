import AppKit
import IbudoCore
import QuickLookUI
import SwiftUI

public struct FilePreviewNativeContent: Equatable {
  public let url: URL?
  public let fallbackTitle: String
  public let resourceLease: FilePreviewResourceLease?

  public init(url: URL?, fallbackTitle: String, resourceLease: FilePreviewResourceLease? = nil) {
    self.url = url
    self.fallbackTitle = fallbackTitle
    self.resourceLease = resourceLease
  }
}

public final class FilePreviewNativeHostContainer: NSView {
  private var displayedState: FilePreviewNativeContent?

  public func release() {
    subviews.forEach { $0.removeFromSuperview() }
    displayedState = nil
  }

  public func update(state: FilePreviewNativeContent, session: FilePreviewNativeSession) {
    guard displayedState != state else {
      return
    }

    displayedState = state
    subviews.forEach { $0.removeFromSuperview() }

    let host = session.makeHost(for: state)
    host.translatesAutoresizingMaskIntoConstraints = false
    addSubview(host)
    NSLayoutConstraint.activate([
      host.leadingAnchor.constraint(equalTo: leadingAnchor),
      host.trailingAnchor.constraint(equalTo: trailingAnchor),
      host.topAnchor.constraint(equalTo: topAnchor),
      host.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
}

@MainActor
public final class FilePreviewNativeSession {
  public static let unsupported = FilePreviewNativeSession(
    accepts: { _ in false },
    hostProvider: { _ in NSView() }
  )

  public static func quickLook() -> FilePreviewNativeSession {
    FilePreviewNativeSession(
      accepts: { content in
        content.url?.isFileURL == true
      },
      hostProvider: { content in
        guard let url = content.url, url.isFileURL else {
          return NSView()
        }
        let preview = QLPreviewView(frame: .zero, style: .normal)
        preview?.previewItem = FilePreviewQuickLookItem(
          url: url,
          title: content.fallbackTitle,
          resourceLease: content.resourceLease
        )
        return preview ?? NSView()
      }
    )
  }

  public private(set) var isReleased = false
  private let accepts: (FilePreviewNativeContent) -> Bool
  private let hostProvider: (FilePreviewNativeContent) -> NSView

  public init(
    accepts: @escaping (FilePreviewNativeContent) -> Bool,
    hostProvider: @escaping (FilePreviewNativeContent) -> NSView
  ) {
    self.accepts = accepts
    self.hostProvider = hostProvider
  }

  public func canLoad(_ state: FilePreviewNativeContent) -> Bool {
    accepts(state)
  }

  public func makeHost(for state: FilePreviewNativeContent) -> NSView {
    hostProvider(state)
  }

  public func release() {
    isReleased = true
  }
}

private final class FilePreviewQuickLookItem: NSObject, QLPreviewItem {
  let previewItemURL: URL?
  let previewItemTitle: String?
  let resourceLease: FilePreviewResourceLease?

  init(url: URL, title: String, resourceLease: FilePreviewResourceLease?) {
    self.previewItemURL = url
    self.previewItemTitle = title
    self.resourceLease = resourceLease
  }
}

public struct FilePreviewNativeHost: NSViewRepresentable {
  public typealias NSViewType = FilePreviewNativeHostContainer

  public let state: FilePreviewNativeContent
  private let session: FilePreviewNativeSession

  public init(
    state: FilePreviewNativeContent,
    session: FilePreviewNativeSession
  ) {
    self.state = state
    self.session = session
  }

  public func makeCoordinator() -> FilePreviewNativeSession {
    session
  }

  public func makeNSView(context: Context) -> FilePreviewNativeHostContainer {
    let container = FilePreviewNativeHostContainer()
    container.update(state: state, session: session)
    return container
  }

  public func updateNSView(_ nsView: FilePreviewNativeHostContainer, context: Context) {
    nsView.update(state: state, session: session)
  }

  public static func dismantleNSView(
    _ nsView: FilePreviewNativeHostContainer,
    coordinator: FilePreviewNativeSession
  ) {
    nsView.release()
    coordinator.release()
  }
}
