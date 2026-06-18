import IbudoCommands
import IbudoCore

enum RootSearchRowFixture {
  static func action(
    actionID: ActionID = "diagnostics.copy_action_context",
    title: String = "Copy Action Context",
    subtitle: String? = "Diagnostics",
    category: String = "System",
    context: ActionContext = .workspace,
    shortcutLabel: String? = nil,
    primaryActionTitle: String = "Open Command",
    secondaryActions: [RootSearchAction]? = nil
  ) -> RootSearchRow {
    let fallbackSecondaryActions = [
      RootSearchAction(title: "Actions", actionID: nil, enabled: false)
    ]

    return RootSearchRow(
      id: "action:\(actionID.rawValue)",
      kind: .action,
      title: title,
      subtitle: subtitle,
      category: category,
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: actionID,
      context: context,
      shortcutLabel: shortcutLabel,
      primaryAction: RootSearchAction(
        title: primaryActionTitle,
        actionID: actionID,
        enabled: true
      ),
      secondaryActions: secondaryActions ?? fallbackSecondaryActions
    )
  }
}
