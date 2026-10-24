import Foundation
import IbudoCore

extension BuiltInActions {
  static func commandPaletteDescriptors(
    availability: @escaping ActionAvailabilityEvaluator,
    handler: ActionHandler?,
    settingsHandler: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil
  ) -> [ActionDescriptor] {
    return [
      descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        category: .commandPalette,
        context: .workspace,
        availability: availability,
        handler: handler
      ),
      descriptor(
        id: "settings.open",
        title: "Open Settings",
        category: .settings,
        context: .workspace,
        availability: { _, _ in
          settingsHandler == nil
            ? .unavailable(
              ActionUnavailable(
                reason: "Settings UI is not available.", diagnosticCode: "missing_settings_ui"))
            : .available
        },
        handler: { _, context, _ in
          guard let settingsHandler else {
            return .unavailable(
              ActionUnavailable(
                reason: "Settings UI is not available.", diagnosticCode: "missing_settings_ui"))
          }
          return settingsHandler(context)
        }
      ),
    ]
  }

  private static func unavailable(
    reason: String,
    diagnosticCode: String
  ) -> ActionAvailabilityEvaluator {
    { _, _ in
      .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
    }
  }
}
