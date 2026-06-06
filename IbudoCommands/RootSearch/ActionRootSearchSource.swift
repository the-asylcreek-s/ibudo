import Foundation
import IbudoCore

public struct ActionRootSearchSource: Sendable {
  private let descriptors: [ActionDescriptor]
  private let shortcutLabels: [ActionID: String]

  public init(registry: ActionRegistry, shortcutLabels: [ActionID: String]) {
    descriptors = registry.allDescriptors()
    self.shortcutLabels = shortcutLabels
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    descriptors.compactMap { descriptor in
      guard descriptor.id != "command_palette.open" || !context.paletteOpen else {
        return nil
      }

      guard context.activeContexts.isEmpty || context.activeContexts.contains(descriptor.context)
      else {
        return nil
      }

      guard descriptor.availability(context.capturedActionContext) == .available else {
        return nil
      }

      guard !descriptor.payloadSchema.fields.contains(where: { $0.value.isRequired }) else {
        return nil
      }

      return RootSearchRow(
        id: "action:\(descriptor.id.rawValue)",
        kind: .action,
        title: descriptor.title,
        subtitle: descriptor.category.rawValue,
        category: Self.searchCategory(for: descriptor.category),
        typeLabel: RootSearchResultKind.action.typeLabel,
        actionID: descriptor.id,
        context: descriptor.context,
        shortcutLabel: shortcutLabels[descriptor.id],
        primaryAction: RootSearchAction(
          title: "Open Command", actionID: descriptor.id, enabled: true),
        secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
      )
    }
  }

  private static func searchCategory(for category: ActionCategory) -> String {
    switch category {
    case .commandPalette, .settings, .workspaceTab, .pane, .terminal, .git:
      "Navigation"
    case .diagnostics, .system:
      "System"
    }
  }
}
