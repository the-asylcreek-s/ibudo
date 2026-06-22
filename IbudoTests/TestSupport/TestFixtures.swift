import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage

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

enum StorageTestFixture {
  static func migratedDatabase() throws -> AppDatabase {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema, .workspaceSessionSchema,
    ]).migrate(database)
    return database
  }
}
