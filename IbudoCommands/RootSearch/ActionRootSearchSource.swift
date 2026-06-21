import Foundation
import IbudoCore

public struct ActionRootSearchSource: Sendable {
  private let descriptors: [ActionDescriptor]
  private let shortcutLabels: [ActionID: String]
  private let availability:
    (@Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability)?

  public init(
    registry: ActionRegistry,
    shortcutLabels: [ActionID: String],
    availability: (@Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability)? = nil
  ) {
    descriptors = registry.allDescriptors()
    self.shortcutLabels = shortcutLabels
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    descriptors.compactMap { descriptor in
      guard descriptor.id != "command_palette.open" || !context.paletteOpen else {
        return nil
      }

      guard descriptor.id != "diagnostics.reset_session_restore" else {
        return nil
      }

      guard context.activeContexts.isEmpty || context.activeContexts.contains(descriptor.context)
      else {
        return nil
      }

      let request = ActionRequest(id: descriptor.id)
      let rowAvailability =
        availability?(request, context.capturedActionContext)
        ?? descriptor.availability(
          request,
          context.capturedActionContext
        )
      guard rowAvailability == .available
      else {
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
    case .commandPalette, .settings, .workspace, .workspaceTab, .pane, .terminal, .git:
      "Navigation"
    case .diagnostics, .system:
      "System"
    }
  }
}
