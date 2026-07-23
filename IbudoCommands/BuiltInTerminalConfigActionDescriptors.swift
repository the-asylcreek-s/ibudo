import Foundation
import IbudoCore

extension BuiltInActions {
  static func terminalConfigDescriptors(
    actions: TerminalConfigActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "terminal.reload_config",
        title: "Reload Terminal Config",
        category: .terminal,
        context: .workspace,
        sideEffects: [.mutatesConfig],
        recordsActivity: true,
        availability: actions.reloadConfigAvailability,
        handler: { _, context, _ in actions.reloadConfig(context) }
      )
    ]
  }
}
