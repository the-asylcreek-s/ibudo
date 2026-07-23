import Foundation
import IbudoCore

extension BuiltInActions {
  static func sessionRestoreDiagnosticDescriptors(
    actions: SessionRestoreDiagnosticActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "diagnostics.reset_session_restore",
        title: "Reset Session Restore",
        category: .diagnostics,
        context: .workspace,
        sideEffects: [.mutatesSession],
        requiresConfirmation: true,
        confirmationPrompt: ActionConfirmationPrompt(
          id: "reset-session-restore",
          title: "Reset Session Restore",
          message: "Clear saved session restore state?",
          destructive: true
        ),
        availability: { _, _ in .available },
        handler: actions.resetSessionRestore
      )
    ]
  }
}
