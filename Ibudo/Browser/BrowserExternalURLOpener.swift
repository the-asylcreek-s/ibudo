import AppKit
import IbudoBrowserRuntime

@MainActor
final class BrowserExternalURLOpener {
  private let openURL: @MainActor (URL) -> Bool
  private let confirmAppLaunch: @MainActor (URL) -> Bool
  private let record: @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void
  private let now: @MainActor () -> Date
  private var isConfirming = false
  private var silencedUntil: [BrowserExternalOpenSource: Date] = [:]

  /// How long a source stays silent after Cancel; each retry restarts it.
  static let silenceAfterCancel: TimeInterval = 5

  init(
    openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
    confirmAppLaunch: @escaping @MainActor (URL) -> Bool = BrowserExternalURLOpener.confirmWithAlert,
    record: @escaping @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void = { _, _ in },
    now: @escaping @MainActor () -> Date = Date.init
  ) {
    self.openURL = openURL
    self.confirmAppLaunch = confirmAppLaunch
    self.record = record
    self.now = now
  }

  func open(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    let result: BrowserExternalOpenResult = openURL(request.url) ? .accepted : .declined
    record(request, result)
    return result
  }

  /// WebKit reports script-dispatched clicks as `.linkActivated`, so page content
  /// cannot prove a user gesture; the user confirms before another app opens.
  func openFromPageContent(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    let scheme = request.url.scheme?.lowercased()
    if scheme == "http" || scheme == "https" { return open(request) }

    // The alert is app-modal and can process navigations from any pane before
    // returning; drop them so pages cannot stack prompts.
    guard !isConfirming else { return .declined }
    // Pages may retry in a loop after Cancel; stay silent while they keep trying.
    if let until = silencedUntil[request.source], now() < until {
      silencedUntil[request.source] = now().addingTimeInterval(Self.silenceAfterCancel)
      return .declined
    }
    isConfirming = true
    defer { isConfirming = false }

    guard confirmAppLaunch(request.url) else {
      silencedUntil[request.source] = now().addingTimeInterval(Self.silenceAfterCancel)
      record(request, .declined)
      return .declined
    }
    return open(request)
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
