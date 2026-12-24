import AppKit
import IbudoBrowserRuntime
import IbudoCore

@MainActor
final class BrowserExternalURLOpener {
  private let openURL: @MainActor (URL) -> Bool
  private let localURL: @MainActor (URL, BrowserExternalOpenSource) -> RelayedURL
  private let confirmAppLaunch: @MainActor (URL) -> Bool
  private let record: @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void
  private let now: @MainActor () -> Date
  private var isConfirming = false
  private var silencedUntil: [BrowserExternalOpenSource: Date] = [:]

  /// How long a source stays silent after Cancel; each retry restarts it.
  static let silenceAfterCancel: TimeInterval = 5

  init(
    openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
    localURL: @escaping @MainActor (URL, BrowserExternalOpenSource) -> RelayedURL = { _, _ in
      .notNeeded
    },
    confirmAppLaunch: @escaping @MainActor (URL) -> Bool = BrowserExternalURLOpener.confirmWithAlert,
    record: @escaping @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void = { _, _ in },
    now: @escaping @MainActor () -> Date = Date.init
  ) {
    self.openURL = openURL
    self.localURL = localURL
    self.confirmAppLaunch = confirmAppLaunch
    self.record = record
    self.now = now
  }

  func open(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    let url: URL?
    let local = localURL(request.url, request.source)
    switch local {
    case .notNeeded: url = request.url
    case .relayed(let relayed): url = relayed
    case .failed, .sshPaneClosed:
      GestureFailurePresenter.report(relay: local)
      url = nil
    }
    let result: BrowserExternalOpenResult = url.map(openURL) == true ? .accepted : .declined
    record(request, result)
    return result
  }

  /// WebKit reports script-dispatched clicks as `.linkActivated`, so page content
  /// cannot prove a user gesture; the user confirms before another app opens.
  func openFromPageContent(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    let scheme = request.url.scheme?.lowercased()
    if scheme == "http" || scheme == "https" { return open(request) }

    guard confirmFromPageContent(source: request.source, confirmation: {
      let confirmed = confirmAppLaunch(request.url)
      if !confirmed { record(request, .declined) }
      return confirmed
    }) else { return .declined }
    return open(request)
  }

  func confirmInPlaceRedirect(_ url: URL, source: BrowserExternalOpenSource) -> Bool {
    confirmFromPageContent(source: source) {
      let alert = NSAlert()
      alert.messageText = "Continue to another website?"
      let host = url.host ?? ""
      let destination = url.port.map { "\(host):\($0)" } ?? host
      alert.informativeText = "Destination: \(destination)\nContinuing may open an external app."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Continue")
      return alert.runModal() == .alertSecondButtonReturn
    }
  }

  private func confirmFromPageContent(
    source: BrowserExternalOpenSource,
    confirmation: () -> Bool
  ) -> Bool {
    // The alert is app-modal and can process navigations from any pane before
    // returning; drop them so pages cannot stack prompts.
    guard !isConfirming else { return false }
    // Pages may retry in a loop after Cancel; stay silent while they keep trying.
    if let until = silencedUntil[source], now() < until {
      silencedUntil[source] = now().addingTimeInterval(Self.silenceAfterCancel)
      return false
    }
    isConfirming = true
    defer { isConfirming = false }

    guard confirmation() else {
      silencedUntil[source] = now().addingTimeInterval(Self.silenceAfterCancel)
      return false
    }
    return true
  }

  private static func confirmWithAlert(_ url: URL) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Open this link in another app?"
    alert.informativeText = String(url.absoluteString.prefix(500))
    alert.addButton(withTitle: "Open")
    alert.addButton(withTitle: "Cancel")
    alert.buttons.first?.keyEquivalent = ""
    return alert.runModal() == .alertFirstButtonReturn
  }
}
