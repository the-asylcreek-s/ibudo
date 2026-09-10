import Foundation
import IbudoCore

extension BuiltInActions {
  static func composerDescriptors(actions: ComposerActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "composer.toggle",
        title: "Toggle Composer",
        category: .composer,
        context: .workspaceTab,
        availability: actions.toggleAvailability,
        handler: actions.toggle
      ),
      descriptor(
        id: "composer.expand",
        title: "Expand Composer",
        category: .composer,
        context: .composer,
        availability: actions.expandAvailability,
        handler: actions.expand
      ),
      descriptor(
        id: "composer.compact",
        title: "Compact Composer",
        category: .composer,
        context: .composer,
        availability: actions.compactAvailability,
        handler: actions.compact
      ),
      descriptor(
        id: "composer.send",
        title: "Send Composer",
        category: .composer,
        context: .composer,
        sideEffects: [.mutatesExternalState],
        availability: actions.sendAvailability,
        handler: actions.send
      ),
      descriptor(
        id: "composer.copy",
        title: "Copy Formatted Composer Text",
        category: .composer,
        context: .composer,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyAvailability,
        handler: actions.copy
      ),
      descriptor(
        id: "composer.clear",
        title: "Clear Composer",
        category: .composer,
        context: .composer,
        availability: actions.clearAvailability,
        handler: actions.clear
      ),
    ]
  }
}
