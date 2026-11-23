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
          message: "Clear saved session restore state? Open terminals keep running. Local sessions not saved again will close on the next launch.",
          destructive: true
        ),
        availability: { _, _ in .available },
        asyncHandler: actions.resetAsync,
        handler: actions.resetSessionRestore
      )
    ]
  }
}
