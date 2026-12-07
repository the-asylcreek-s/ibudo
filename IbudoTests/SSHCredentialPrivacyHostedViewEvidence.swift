import AppKit
import IbudoAppShell
import SwiftUI

struct SSHCredentialPrivacyHostedViewEvidence {
  let accessibilityArtifact: Data
  let snapshotArtifact: Data
  let containsEnteredState: Bool

  @MainActor
  static func capture(editor: SSHProfileEditorState) throws -> Self {
    let host = NSHostingView(
      rootView: SSHProfileEditorView(
        editor: editor,
        save: { _ in },
        cancel: {}))
    host.frame = NSRect(x: 0, y: 0, width: 720, height: 760)
    // SwiftUI builds its accessibility nodes only once something asks for enhanced UI, as
    // assistive clients and window managers do. Ask in-process so the capture never depends
    // on which of those happen to be running.
    let enhancedUserInterface = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previousEnhancedUserInterface = NSApp.accessibilityAttributeValue(enhancedUserInterface)
    NSApp.accessibilitySetValue(true, forAttribute: enhancedUserInterface)
    defer {
      NSApp.accessibilitySetValue(
        previousEnhancedUserInterface ?? false, forAttribute: enhancedUserInterface)
    }
    host.layoutSubtreeIfNeeded()

    let accessibilityText = accessibilityText(in: host)
    let visibleText = visibleText(in: host)
    guard let representation = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      throw SSHCredentialPrivacyHostedViewFailure.snapshotUnavailable
    }
    host.cacheDisplay(in: host.bounds, to: representation)
    guard let snapshot = representation.representation(using: .png, properties: [:]) else {
      throw SSHCredentialPrivacyHostedViewFailure.snapshotUnavailable
    }
    return Self(
      accessibilityArtifact: Data(
        "accessibility=\(accessibilityText);visible_text=\(visibleText)".utf8),
      snapshotArtifact: snapshot,
      containsEnteredState: accessibilityText.contains("Entered"))
  }

  @MainActor
  private static func accessibilityText(in view: NSView) -> String {
    accessibilityText(in: view, depth: 0).joined(separator: " ")
  }

  @MainActor
  private static func accessibilityText(in element: Any, depth: Int) -> [String] {
    guard depth < 20 else { return [] }
    if let view = element as? NSView {
      let own = [
        view.accessibilityLabel(),
        view.accessibilityHelp(),
        view.accessibilityIdentifier(),
        view.accessibilityValue() as? String,
      ].compactMap { $0 }
      let children = view.accessibilityChildren() ?? []
      return own
        + children.flatMap { accessibilityText(in: $0, depth: depth + 1) }
        + view.subviews.flatMap { accessibilityText(in: $0, depth: depth + 1) }
    }
    // SwiftUI nodes conform to the protocol without subclassing NSAccessibilityElement.
    guard element is NSAccessibilityElementProtocol else { return [] }
    let node = element as AnyObject
    let value: Any? = node.accessibilityValue?()
    let own: [String] = [
      node.accessibilityLabel?(),
      node.accessibilityHelp?(),
      node.accessibilityIdentifier?(),
      value as? String,
    ].compactMap { $0 }
    let children: [Any] = node.accessibilityChildren?() ?? []
    return own + children.flatMap { accessibilityText(in: $0, depth: depth + 1) }
  }

  @MainActor
  private static func visibleText(in view: NSView) -> String {
    let own: [String]
    if let field = view as? NSTextField, !(field is NSSecureTextField) {
      own = [field.stringValue]
    } else {
      own = []
    }
    return (own + view.subviews.map(visibleText(in:)))
      .joined(separator: " ")
  }
}

private enum SSHCredentialPrivacyHostedViewFailure: Error {
  case snapshotUnavailable
}
