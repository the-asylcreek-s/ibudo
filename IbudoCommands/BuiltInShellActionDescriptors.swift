import Foundation
import IbudoCore

extension BuiltInActions {
  static func commandPaletteDescriptors(
    availability: @escaping ActionAvailabilityEvaluator,
    handler: ActionHandler?,
    scopeHandler: (@Sendable (ActionContextSnapshot, PaletteScope) -> ActionDispatchResult)? = nil,
    settingsHandler: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    addServerHandler: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    editProgramsHandler: (@Sendable (String?) -> ActionDispatchResult)? = nil,
    checkForUpdatesHandler: (@Sendable () -> ActionDispatchResult)? = nil,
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
            reason: "Linked servers are unavailable.",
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
        id: "program.edit",
        title: "Edit Programs…",
        category: .settings,
        context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: [
          "program": ActionPayloadField(.string, required: false)
        ]),
        availability: { _, _ in
          if editProgramsHandler != nil { return .available }
          return .unavailable(
            ActionUnavailable(
              reason: "Settings UI is not available.", diagnosticCode: "missing_settings_ui"))
        },
        handler: editProgramsHandler.map { editPrograms in
          { @Sendable request, _, _ in
            guard case .string(let program)? = request.payload["program"] else {
              return editPrograms(nil)
            }
            return editPrograms(program)
          }
        }
      ),
      descriptor(
        id: "updates.check",
        title: "Check for Updates…",
        category: .settings,
        context: .workspace,
        availability: { _, _ in
          if checkForUpdatesHandler != nil { return .available }
          return .unavailable(
            ActionUnavailable(
              reason: "This build does not update itself.", diagnosticCode: "missing_updater"))
        },
        handler: checkForUpdatesHandler.map { checkForUpdates in
          { @Sendable _, _, _ in checkForUpdates() }
        }
      ),
      descriptor(
        id: "servers.add",
        title: "Link a Server…",
        keywords: ["add", "remote"],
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

  static func panePopupDescriptors(_ popup: PanePopupActionHandlers?) -> [ActionDescriptor] {
    [
      ownWindowDescriptor(
        id: "popup.open", title: "Open in Popup",
        unavailable: ActionUnavailable(
          reason: "Select a terminal pane to open in a popup.",
          diagnosticCode: "popup_needs_terminal_pane"),
        canRun: popup?.canOpen, run: popup?.open),
      ownWindowDescriptor(
        id: "popup.put_back", title: "Put Back Popup",
        unavailable: ActionUnavailable(
          reason: "No pane is in a popup.", diagnosticCode: "popup_not_open"),
        canRun: popup?.canPutBack, run: popup?.putBack),
      ownWindowDescriptor(
        id: "popup.minimise", title: "Minimise or Reopen Popup",
        unavailable: ActionUnavailable(
          reason: "No pane is in a popup.", diagnosticCode: "popup_not_open"),
        canRun: popup?.canPutBack, run: popup?.toggleMinimised),
    ]
  }

  static func floatingPaneDescriptors(
    _ floating: FloatingPaneActionHandlers?
  ) -> [ActionDescriptor] {
    let notFloating = ActionUnavailable(
      reason: "No pane is floating.", diagnosticCode: "floating_pane_not_open")
    return [
      ownWindowDescriptor(
        id: "terminal.new_floating_pane", title: "New Floating Pane",
        unavailable: floatingPaneAlreadyOpen,
        canRun: floating?.canOpen, run: { floating?.open(nil) }),
      ownWindowDescriptor(
        id: "terminal.close_floating_pane", title: "Close Floating Pane",
        unavailable: notFloating, canRun: floating?.isOpen, run: floating?.close),
      ownWindowDescriptor(
        id: "terminal.dock_floating_pane", title: "Dock Floating Pane",
        unavailable: notFloating, canRun: floating?.isOpen, run: floating?.showDockMenu),
    ]
      + FloatingPaneDock.allCases.map { place in
        ownWindowDescriptor(
          id: place.actionID, title: place.actionTitle, unavailable: notFloating,
          canRun: floating?.isOpen, run: { floating?.dock(place) })
      }
  }

  static let floatingPaneAlreadyOpen = ActionUnavailable(
    reason: "A floating pane is already open.", diagnosticCode: "floating_pane_open")

  private static func ownWindowDescriptor(
    id: ActionID, title: String, unavailable: ActionUnavailable,
    canRun: (@Sendable () -> Bool)?, run: (@Sendable () -> Void)?
  ) -> ActionDescriptor {
    descriptor(
      id: id, title: title, category: .terminal, context: .workspace,
      availability: { _, _ in canRun?() == true ? .available : .unavailable(unavailable) },
      handler: { _, _, _ in
        guard let run else { return .unavailable(unavailable) }
        run()
        return .succeeded(ActionDispatchReceipt(actionID: id))
      })
  }
}
