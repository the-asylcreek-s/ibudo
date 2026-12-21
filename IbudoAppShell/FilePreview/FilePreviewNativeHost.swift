import AppKit
import IbudoCore
import PDFKit
import QuickLookUI
import SwiftUI

public struct FilePreviewNativeContent: Equatable {
  public let url: URL?
  public let fallbackTitle: String
  public let resourceLease: FilePreviewResourceLease?
  /// Identifies the bytes behind a stable URL; a change asks the host to reload them in place.
  public let version: String?

  public init(
    url: URL?, fallbackTitle: String, resourceLease: FilePreviewResourceLease? = nil,
    version: String? = nil
  ) {
    self.url = url
    self.fallbackTitle = fallbackTitle
    self.resourceLease = resourceLease
    self.version = version
  }
}

public final class FilePreviewNativeHostContainer: NSView {
  private var displayedState: FilePreviewNativeContent?

  public func release() {
    (subviews.first as? FilePreviewPDFView)?.rememberPosition()
    subviews.forEach { $0.removeFromSuperview() }
    displayedState = nil
  }

  public func update(state: FilePreviewNativeContent, session: FilePreviewNativeSession) {
    guard displayedState != state else {
      return
    }

    let previous = displayedState
    displayedState = state
    if let host = subviews.first, let previous, previous.url == state.url,
      previous.resourceLease === state.resourceLease
    {
      session.refreshHost(host)
      return
    }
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

  public static func quickLook(pdfPosition: FilePreviewPDFPositionMemory? = nil)
    -> FilePreviewNativeSession
  {
    FilePreviewNativeSession(
      accepts: { content in
        content.url?.isFileURL == true
      },
      hostProvider: { content in
        guard let url = content.url, url.isFileURL else {
          return NSView()
        }
        if url.pathExtension.lowercased() == "pdf" {
          return FilePreviewPDFView(
            url: url, resourceLease: content.resourceLease, memory: pdfPosition)
        }
        let preview = QLPreviewView(frame: .zero, style: .normal)
        preview?.previewItem = FilePreviewQuickLookItem(
          url: url,
          title: content.fallbackTitle,
          resourceLease: content.resourceLease
        )
        return preview ?? NSView()
      },
      refreshHost: { host in
        if let pdf = host as? FilePreviewPDFView {
          pdf.reload()
        } else {
          (host as? QLPreviewView)?.refreshPreviewItem()
        }
      }
    )
  }

  public private(set) var isReleased = false
  private let accepts: (FilePreviewNativeContent) -> Bool
  private let hostProvider: (FilePreviewNativeContent) -> NSView
  private let refreshHostProvider: (NSView) -> Void

  public init(
    accepts: @escaping (FilePreviewNativeContent) -> Bool,
    hostProvider: @escaping (FilePreviewNativeContent) -> NSView,
    refreshHost: @escaping (NSView) -> Void = { _ in }
  ) {
    self.accepts = accepts
    self.hostProvider = hostProvider
    self.refreshHostProvider = refreshHost
  }

  public func canLoad(_ state: FilePreviewNativeContent) -> Bool {
    accepts(state)
  }

  public func makeHost(for state: FilePreviewNativeContent) -> NSView {
    hostProvider(state)
  }

  /// Reloads the shown file in place after its bytes changed under the same URL.
  public func refreshHost(_ host: NSView) {
    refreshHostProvider(host)
  }

  public func release() {
    isReleased = true
  }
}

public struct FilePreviewPDFPosition: Equatable {
  public let pageIndex: Int
  public let point: CGPoint
}

/// Where the reader was in a PDF. Its owner outlives the pane view, which tab switches rebuild.
@MainActor
public final class FilePreviewPDFPositionMemory {
  public var position: FilePreviewPDFPosition?
  /// The file the position belongs to. A view released after its pane moved on to another file
  /// still records its own position, which must not carry over to that file.
  fileprivate var url: URL?

  public init() {}
}

/// QuickLook shows PDFs out of process and its refresh returns to page 1, so PDFs render here,
/// where a reload can return to the page and point the reader was on.
final class FilePreviewPDFView: PDFView {
  private let url: URL
  private let resourceLease: FilePreviewResourceLease?
  private let memory: FilePreviewPDFPositionMemory?

  init(
    url: URL, resourceLease: FilePreviewResourceLease?, memory: FilePreviewPDFPositionMemory? = nil
  ) {
    self.url = url
    self.resourceLease = resourceLease
    self.memory = memory
    super.init(frame: .zero)
    autoScales = true
    displayMode = .singlePageContinuous
    document = PDFDocument(url: url)
    if let memory, memory.url == url, let position = memory.position { restore(position) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  var position: FilePreviewPDFPosition? {
    guard let destination = currentDestination, let page = destination.page, let document else {
      return nil
    }
    return FilePreviewPDFPosition(pageIndex: document.index(for: page), point: destination.point)
  }

  func rememberPosition() {
    memory?.url = url
    memory?.position = position
  }

  /// Moves the new pages into the shown document: assigning `document` blanks the view for a few
  /// hundred milliseconds while PDFKit renders the replacement.
  func reload() {
    let position = position
    guard let reloaded = PDFDocument(url: url) else { return }
    guard let document else {
      document = reloaded
      return
    }
    let stalePageCount = document.pageCount
    for index in 0..<reloaded.pageCount {
      if let page = reloaded.page(at: index) { document.insert(page, at: document.pageCount) }
    }
    for _ in 0..<stalePageCount { document.removePage(at: 0) }
    if let position { restore(position) }
  }

  private func restore(_ position: FilePreviewPDFPosition) {
    guard let document, document.pageCount > 0,
      let page = document.page(at: min(position.pageIndex, document.pageCount - 1))
    else { return }
    go(to: PDFDestination(page: page, at: position.point))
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
