import Foundation
import IbudoCore

extension BuiltInActions {
  static func commandPaletteDescriptors(
    availability: @escaping ActionAvailabilityEvaluator,
    handler: ActionHandler?,
    scopeHandler: (@Sendable (ActionContextSnapshot, PaletteScope) -> ActionDispatchResult)? = nil,
    settingsHandler: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    addServerHandler: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    setServerEnabledAvailability: ActionAvailabilityEvaluator? = nil,
    setServerEnabledHandler: AsyncActionHandler? = nil
  ) -> [ActionDescriptor] {
    let serverTogglePayloadSchema = ActionPayloadSchema(fields: [
      "server": ActionPayloadField(.string)
    ])
    let serverToggleAvailability: ActionAvailabilityEvaluator =
      setServerEnabledAvailability ?? { _, _ in
        if setServerEnabledHandler != nil { return .available }
        return .unavailable(
          ActionUnavailable(
            reason: "Remote servers are unavailable.",
            diagnosticCode: "missing_remote_servers_runtime"))
      }
    return [
      descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        category: .commandPalette,
        context: .workspace,
        availability: availability,
        handler: handler
      ),
    ]
      + PaletteScopes.all.map { scope in
        descriptor(
          id: scope.actionID,
          title: "Search \(scope.title)",
          category: .commandPalette,
          context: .workspace,
          availability: { request, context in
            scopeHandler == nil
              ? .unavailable(
                ActionUnavailable(
                  reason: "Command palette UI is not available.",
                  diagnosticCode: "missing_command_palette_ui"))
              : availability(request, context)
          },
          handler: scopeHandler.map { open in
            { @Sendable _, context, _ in open(context, scope) }
          })
      }
      + [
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
      descriptor(
        id: "servers.add",
        title: "Add Server…",
        category: .settings,
        context: .workspace,
        availability: { _, _ in
          if addServerHandler != nil { return .available }
          return .unavailable(
            ActionUnavailable(
              reason: "Settings UI is not available.", diagnosticCode: "missing_settings_ui"))
        },
        handler: addServerHandler.map { addServer in
          { @Sendable _, context, _ in addServer(context) }
        }
      ),
      descriptor(
        id: "servers.turn_on",
        title: "Turn On Server",
        category: .settings,
        context: .workspace,
        payloadSchema: serverTogglePayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: serverToggleAvailability,
        asyncHandler: setServerEnabledHandler
      ),
      descriptor(
        id: "servers.turn_off",
        title: "Turn Off Server",
        category: .settings,
        context: .workspace,
        payloadSchema: serverTogglePayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: serverToggleAvailability,
        asyncHandler: setServerEnabledHandler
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
