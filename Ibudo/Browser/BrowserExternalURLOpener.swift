import AppKit
import IbudoBrowserRuntime

@MainActor
struct BrowserExternalURLOpener {
  var openURL: @MainActor (URL) -> Bool = { url in
    NSWorkspace.shared.open(url)
  }

  func open(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    openURL(request.url) ? .accepted : .declined
  }
}
