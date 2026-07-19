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
    guard let element = element as? NSAccessibilityElement else { return [] }
    let own = [
      element.accessibilityLabel(),
      element.accessibilityHelp(),
      element.accessibilityIdentifier(),
      element.accessibilityValue() as? String,
    ].compactMap { $0 }
    return own
      + (element.accessibilityChildren() ?? []).flatMap {
        accessibilityText(in: $0, depth: depth + 1)
      }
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
