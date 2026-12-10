import Foundation
import IbudoCore

public struct ActionRootSearchSource: Sendable {
  private let descriptors: [ActionDescriptor]
  private let descriptorsByID: [ActionID: ActionDescriptor]
  private let paletteOptionsByID: [ActionID: @Sendable (ActionContextSnapshot) -> ActionPaletteOptions]
  private let shortcut: @Sendable (ActionRequest) -> ShortcutDisplay?
  private let availability:
    (@Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability)?

  public init(
    registry: ActionRegistry,
    shortcutLabels: [ActionID: ShortcutDisplay],
    availability: (@Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability)? = nil
  ) {
    descriptors = registry.allDescriptors()
    descriptorsByID = Self.index(descriptors)
    paletteOptionsByID = Self.paletteOptions(descriptors)
    shortcut = { request in shortcutLabels[request.id] }
    self.availability = availability
  }

  public init(
    registry: ActionRegistry,
    shortcut: @escaping @Sendable (ActionRequest) -> ShortcutDisplay?,
    availability: (@Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability)? = nil
  ) {
    descriptors = registry.allDescriptors()
    descriptorsByID = Self.index(descriptors)
    paletteOptionsByID = Self.paletteOptions(descriptors)
    self.shortcut = shortcut
    self.availability = availability
  }

  private init(copying source: Self, paletteOptionsByID: [ActionID: @Sendable (ActionContextSnapshot) -> ActionPaletteOptions]) {
    descriptors = source.descriptors
    descriptorsByID = source.descriptorsByID
    shortcut = source.shortcut
    availability = source.availability
    self.paletteOptionsByID = paletteOptionsByID
  }

  /// A forwarded workspace reads ⌘K options from its own registry, whose handlers talk to the owner's repository;
  /// this registry's handlers would look for the repository on this Mac.
  public func usingPaletteOptions(from registry: ActionRegistry) -> Self {
    Self(copying: self, paletteOptionsByID: Self.paletteOptions(registry.allDescriptors()))
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    descriptors.compactMap { descriptor in
      guard descriptor.id != "command_palette.open" || !context.paletteOpen else {
        return nil
      }

      guard descriptor.id != "diagnostics.reset_session_restore" else {
        return nil
      }

      guard descriptor.listsInPaletteRoot else {
        return nil
      }

      // Scopes get their own rows, which appear only when they have data.
      guard !PaletteScopes.isScopeAction(descriptor.id) else {
        return nil
      }

      guard context.activeContexts.isEmpty || context.activeContexts.contains(descriptor.context)
      else {
        return nil
      }

      let request = ActionRequest(id: descriptor.id)
      guard !descriptor.payloadSchema.fields.contains(where: { $0.value.isRequired }) else {
        return nil
      }

      let captured = context.capturedActionContext
      let options = paletteOptionsByID[descriptor.id]?(captured) ?? .none
      let variants = options.variants.compactMap { variantAction($0, context: captured) }
      let primaryAction: RootSearchAction
      if let reason = options.primaryDisabledReason {
        // The plain action needs a choice, so the row stays and the choices sit on ⌘K.
        guard !variants.isEmpty else { return nil }
        primaryAction = RootSearchAction(
          title: "\(reason): ⌘K", actionID: nil, enabled: false,
          unavailableReason: "\(reason) from the actions list (⌘K).")
      } else {
        let rowAvailability =
          availability?(request, captured) ?? descriptor.availability(request, captured)
        guard rowAvailability == .available else { return nil }
        primaryAction = RootSearchAction(
          title: "Open Command", actionID: descriptor.id, enabled: true)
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
        shortcut: shortcut(request),
        primaryAction: primaryAction,
        secondaryActions: variants.isEmpty
          ? [RootSearchAction(title: "Actions", actionID: nil, enabled: false)] : variants,
        searchableText: descriptor.keywords.joined(separator: " "),
        actionCategory: descriptor.category
      )
    }
  }

  /// A variant shows on ⌘K only while it can run, so the list holds no dead entries.
  private func variantAction(
    _ variant: ActionPaletteVariant, context: ActionContextSnapshot
  ) -> RootSearchAction? {
    let request = variant.request
    let variantAvailability =
      availability?(request, context)
      ?? descriptorsByID[request.id]?.availability(request, context)
    guard variantAvailability == .available else { return nil }
    return RootSearchAction(
      title: variant.title, actionID: request.id, payload: request.payload, enabled: true)
  }

  private static func paletteOptions(
    _ descriptors: [ActionDescriptor]
  ) -> [ActionID: @Sendable (ActionContextSnapshot) -> ActionPaletteOptions] {
    Dictionary(
      descriptors.compactMap { descriptor in descriptor.paletteOptions.map { (descriptor.id, $0) } },
      uniquingKeysWith: { first, _ in first })
  }

  private static func index(_ descriptors: [ActionDescriptor]) -> [ActionID: ActionDescriptor] {
    Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  private static func searchCategory(for category: ActionCategory) -> String {
    switch category {
    case .commandPalette, .settings, .workspace, .workspaceTab, .pane, .terminal, .ssh, .browser,
      .filePreview, .fileTree, .git:
      "Navigation"
    case .composer:
      "Composer"
    case .snippets:
      "Snippets"
    case .diagnostics, .system:
      "System"
    }
  }
}
