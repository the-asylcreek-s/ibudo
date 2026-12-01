import IbudoCore

extension TerminalRuntimeRegistry {
  public func pasteText(
    _ text: String,
    to paneContentID: PaneContentID
  ) -> TerminalPasteDeliveryResult {
    pasteText(text, to: paneContentID, binding: { $0.pasteFromClipboard(to: paneContentID) })
  }

  /// A timeout can warn while delivery is still pending on the current stream.
  public func pasteText(
    _ text: String, to paneContentID: PaneContentID,
    onTimeout: @escaping @MainActor () -> Void = {},
    acknowledge: @escaping @MainActor (TerminalPasteDeliveryResult) -> Void
  ) -> TerminalPasteDeliveryResult? {
    guard entries[paneContentID]?.state == .running,
      let adapter = adapter as? TerminalAcknowledgedClipboardPasteDeliveringAdapter
    else {
      return pasteText(text, to: paneContentID)
    }
    guard adapter.canAcknowledgeClipboardPaste(to: paneContentID) else {
      return .unavailable(paneContentID, reason: "Terminal cannot acknowledge the paste right now.",
        diagnosticCode: "terminal_paste_ack_unavailable")
    }

    let result = pasteText(text, to: paneContentID) { _ in
      adapter.pasteFromClipboard(to: paneContentID, onTimeout: onTimeout) { result in
        let code: ComposerSendDiagnosticCode
        switch result {
        case .delivered:
          acknowledge(.delivered(paneContentID))
          return
        case .outcomeUnknown: code = .terminalPasteOutcomeUnknown
        case .tooLarge: code = .terminalPasteTooLarge
        }
        acknowledge(.failed(
          paneContentID, message: code.pasteFailureMessage, diagnosticCode: code.rawValue))
      }
    }
    return result.didDeliver ? nil : result
  }

  private func pasteText(
    _ text: String, to paneContentID: PaneContentID, binding: (TerminalClipboardPasteDeliveringAdapter) -> Bool
  ) -> TerminalPasteDeliveryResult {
    guard entries[paneContentID]?.state == .running else {
      return .unavailable(
        paneContentID,
        reason: "Terminal is not running.",
        diagnosticCode: "terminal_paste_not_running"
      )
    }

    guard let adapter = adapter as? TerminalClipboardPasteDeliveringAdapter else {
      return .unavailable(
        paneContentID,
        reason: "Terminal runtime does not support clipboard paste.",
        diagnosticCode: "terminal_paste_unsupported"
      )
    }

    guard let snapshot = pasteboard.snapshot() else {
      return .failed(
        paneContentID,
        message: "Could not snapshot the pasteboard.",
        diagnosticCode: "terminal_pasteboard_snapshot_failed"
      )
    }

    guard pasteboard.canRestore(snapshot) else {
      return .failed(
        paneContentID,
        message: "Could not restore the pasteboard.",
        diagnosticCode: "terminal_pasteboard_restore_failed"
      )
    }

    guard pasteboard.writeString(text) else {
      guard pasteboard.restore(snapshot) else {
        return .failed(
          paneContentID,
          message: "Could not restore the pasteboard.",
          diagnosticCode: "terminal_pasteboard_restore_failed"
        )
      }
      return .failed(
        paneContentID,
        message: "Could not write text to the pasteboard.",
        diagnosticCode: "terminal_pasteboard_write_failed"
      )
    }

    let didPaste = binding(adapter)
    let didRestore = pasteboard.restore(snapshot)

    guard didRestore else {
      let message = "Could not restore the pasteboard."
      let code = "terminal_pasteboard_restore_failed"
      if didPaste {
        record(
          "terminal.paste.restore_failed", paneContentID: paneContentID, state: .running,
          metadataAttributes: ["diagnostic.code": code])
        return .deliveredWithPasteboardRestoreFailure(paneContentID, message: message, diagnosticCode: code)
      }
      return .failed(paneContentID, message: message, diagnosticCode: code)
    }

    guard didPaste else {
      return .failed(
        paneContentID,
        message: "Terminal paste binding failed.",
        diagnosticCode: "terminal_paste_binding_failed"
      )
    }

    return .delivered(paneContentID)
  }
}
