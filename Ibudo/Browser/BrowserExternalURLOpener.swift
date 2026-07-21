import AppKit
import IbudoBrowserRuntime

@MainActor
struct BrowserExternalURLOpener {
  var openURL: @MainActor (URL) -> Bool = { url in
    NSWorkspace.shared.open(url)
  }
  var record: @MainActor (BrowserExternalOpenRequest, BrowserExternalOpenResult) -> Void = {
    _, _ in
  }

  func open(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    let result: BrowserExternalOpenResult = openURL(request.url) ? .accepted : .declined
    record(request, result)
    return result
  }
}
