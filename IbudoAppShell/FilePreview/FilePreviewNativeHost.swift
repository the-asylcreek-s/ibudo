import AppKit
import IbudoCore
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
    (subviews.first as? FilePreviewPDFPreviewView)?.rememberPosition()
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
        let isPDF = url.pathExtension.lowercased() == "pdf"
        let preview =
          isPDF
          ? FilePreviewPDFPreviewView(frame: .zero, style: .normal)
          : QLPreviewView(frame: .zero, style: .normal)
        preview?.previewItem = FilePreviewQuickLookItem(
          url: url,
          title: content.fallbackTitle,
          resourceLease: content.resourceLease
        )
        if let pdf = preview as? FilePreviewPDFPreviewView {
          pdf.memory = pdfPosition
          if let pdfPosition, pdfPosition.url == url { pdf.restore(pdfPosition.displayState) }
        }
        return preview ?? NSView()
      },
      refreshHost: { host in
        if let pdf = host as? FilePreviewPDFPreviewView {
          pdf.refreshKeepingPage()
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

/// Where the reader was in a PDF. Its owner outlives the pane view, which tab switches rebuild.
@MainActor
public final class FilePreviewPDFPositionMemory {
  /// Quick Look's opaque display state, which holds the PDF's page.
  public var displayState: Any?
  /// The file the state belongs to. A view released after its pane moved on to another file
  /// still records its own state, which must not carry over to that file.
  fileprivate var url: URL?

  public init() {}
}

/// Quick Look opens a PDF on page 1 at every load, a refresh included. Its display state holds the
/// page, but a load resets that state a few tens of milliseconds later and ignores a state set
/// before the reset, so the saved state is put back once the reset lands.
class FilePreviewPDFPreviewView: QLPreviewView {
  /// How long a restore waits for the load's reset; a slower load stays on page 1.
  static let restoreWindow: TimeInterval = 2
  var memory: FilePreviewPDFPositionMemory?
  private(set) var stateToRestore: NSObject?
  private var restoreDeadline = Date.distantPast
  private var restoreTimer: Timer?

  func refreshKeepingPage() {
    let state = stateToRestore ?? displayState
    refreshPreviewItem()
    restore(state)
  }

  func restore(_ state: Any?) {
    finishRestore()
    guard let state = state as? NSObject else { return }
    stateToRestore = state
    restoreDeadline = Date().addingTimeInterval(Self.restoreWindow)
    let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] timer in
      guard let self else { return timer.invalidate() }
      MainActor.assumeIsolated { self.putStateBack() }
    }
    RunLoop.main.add(timer, forMode: .common)
    restoreTimer = timer
  }

  /// Leaving the window ends this view's reading, whether or not its pane releases it.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      rememberPosition()
      finishRestore()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  func rememberPosition() {
    guard let state = stateToRestore ?? (displayState as? NSObject) else { return }
    memory?.url = previewItem?.previewItemURL
    memory?.displayState = state
  }

  private func putStateBack() {
    guard let state = stateToRestore, Date() < restoreDeadline else { return finishRestore() }
    let shown = displayState as? NSObject
    guard shown?.isEqual(state) != true else { return }
    displayState = state
    // The state reads empty until the file loads, so the first one shown is the load's reset.
    if shown != nil { finishRestore() }
  }

  private func finishRestore() {
    restoreTimer?.invalidate()
    restoreTimer = nil
    stateToRestore = nil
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
