import AppKit
import IbudoAppShell
import IbudoCore

extension IbudoRuntime {
  func openExternalFiles(_ urls: [URL], fallbackWindow: NSWindow?) {
    let app = NSApplication.shared
    let windows = [app.keyWindow, app.mainWindow] + app.orderedWindows + [fallbackWindow]
    for window in windows.compactMap({ $0 }) {
      guard var context = AppShellRouteContextProvider.actionContext(for: window) else { continue }
      context.focusedWindowID = String(window.windowNumber)
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
      for url in urls {
        let request = ActionRequest(id: "file_preview.open", payload: ["path": .string(url.path)])
        let result = actionDispatcher.dispatch(request, context: context)
        observeRuntimePostDispatch(runtime: self, request: request, result: result)
        GestureFailurePresenter.report(result)
      }
      return
    }
  }
}
