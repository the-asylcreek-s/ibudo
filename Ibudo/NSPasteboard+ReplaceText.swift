import AppKit

extension NSPasteboard {
  /// Replaces the contents with `text`. Returns false when the pasteboard refuses the write.
  func replaceContents(withText text: String) -> Bool {
    clearContents()
    return setString(text, forType: .string)
  }

  /// A copy action bound to this pasteboard. AppKit documents NSPasteboard as safe to use from
  /// any thread but does not mark it `Sendable`, which the `@Sendable` copy closures need.
  func textWriter() -> @Sendable (String) -> Bool {
    nonisolated(unsafe) let pasteboard = self
    return { pasteboard.replaceContents(withText: $0) }
  }
}
