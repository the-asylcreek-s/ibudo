import AppKit
import ObjectiveC

@MainActor
public final class NativeShortcutBridge {
  public typealias Handler = @MainActor (NSEvent) -> Bool

  private static var installed = false
  private static var activeHandler: Handler?

  private let handler: Handler

  public init(handler: @escaping Handler) {
    self.handler = handler
  }

  public static func install(handler: @escaping Handler) {
    activeHandler = handler
    guard !installed else { return }

    let original = #selector(NSWindow.performKeyEquivalent(with:))
    let replacement = #selector(NSWindow.ibudoPerformKeyEquivalent(with:))
    guard
      let originalMethod = class_getInstanceMethod(NSWindow.self, original),
      let replacementMethod = class_getInstanceMethod(NSWindow.self, replacement)
    else {
      return
    }
    method_exchangeImplementations(originalMethod, replacementMethod)
    installed = true
  }

  public func handleKeyEquivalent(
    _ event: NSEvent,
    fallback: () -> Bool
  ) -> Bool {
    guard event.type == .keyDown else {
      return fallback()
    }
    if handler(event) {
      return true
    }
    return fallback()
  }

  fileprivate static func handleInstalledKeyEquivalent(
    _ event: NSEvent,
    fallback: () -> Bool
  ) -> Bool {
    guard let activeHandler else {
      return fallback()
    }
    return NativeShortcutBridge(handler: activeHandler)
      .handleKeyEquivalent(event, fallback: fallback)
  }
}

extension NSWindow {
  @objc fileprivate func ibudoPerformKeyEquivalent(with event: NSEvent) -> Bool {
    NativeShortcutBridge.handleInstalledKeyEquivalent(event) {
      ibudoPerformKeyEquivalent(with: event)
    }
  }
}
