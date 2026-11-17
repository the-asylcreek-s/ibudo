import AppKit
import IbudoBrowserRuntime

@MainActor
struct BrowserExternalURLOpener {
  var openURL: @MainActor (URL) -> Bool = { url in
    NSWorkspace.shared.open(url)
  }
  var confirmAppLaunch: @MainActor (URL) -> Bool = BrowserExternalURLOpener.confirmWithAlert
  var record: @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void = {
    _, _ in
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
    guard scheme == "http" || scheme == "https" || confirmAppLaunch(request.url) else {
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
