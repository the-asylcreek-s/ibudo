import Foundation
import IbudoCore

extension BuiltInActions {
  static func terminalConfigDescriptors(
    actions: TerminalConfigActionHandlers
  ) -> [ActionDescriptor] {
    let commonFields: [String: ActionPayloadField] = ["setting": .init(.string)]
    let writeFields = commonFields.merging(["expected_revision": .init(.string)]) { current, _ in
      current
    }
    let availability: ActionAvailabilityEvaluator = { _, _ in
      actions.settings == nil
        ? .unavailable(
          ActionUnavailable(
            reason: "Settings are unavailable.", diagnosticCode: "missing_settings_runtime"))
        : .available
    }
    return [
      descriptor(
        id: "settings.get", title: "Get Setting", category: .settings, context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: commonFields),
        availability: availability, asyncHandler: actions.settings
      ),
      descriptor(
        id: "settings.set", title: "Set Setting", category: .settings, context: .workspace,
        payloadSchema: ActionPayloadSchema(
          fields: writeFields.merging(["value": .init(.scalar)]) {
            current, _ in current
          }),
        sideEffects: [.mutatesConfig], availability: availability, asyncHandler: actions.settings
      ),
      descriptor(
        id: "settings.reset", title: "Reset Setting", category: .settings, context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: writeFields),
        sideEffects: [.mutatesConfig], availability: availability, asyncHandler: actions.settings
      ),
      descriptor(
        id: "terminal.reload_config",
        title: "Reload Terminal Config",
        category: .terminal,
        context: .workspace,
        sideEffects: [.mutatesConfig],
        recordsActivity: true,
        availability: actions.reloadConfigAvailability,
        handler: { _, context, _ in actions.reloadConfig(context) }
      ),
    ]
  }
}
