import IbudoCommands
import IbudoCore

enum RootSearchRowFixture {
  static func action(
    actionID: ActionID = "diagnostics.copy_action_context",
    title: String = "Copy Action Context",
    subtitle: String? = "Diagnostics",
    category: String = "System",
    context: ActionContext = .workspace,
    shortcut: ShortcutDisplay? = nil,
    primaryActionTitle: String = "Run",
    secondaryActions: [RootSearchAction]? = nil,
    actionCategory: ActionCategory? = nil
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
      shortcut: shortcut,
      primaryAction: RootSearchAction(
        title: primaryActionTitle,
        actionID: actionID,
        enabled: true
      ),
      secondaryActions: secondaryActions ?? fallbackSecondaryActions,
      actionCategory: actionCategory
    )
  }

  /// Shaped like `FileSearchRootSearchSource` rows: basename title, relative path subtitle.
  static func file(_ relativePath: String, root: String = "/workspace") -> RootSearchRow {
    let basename = relativePath.split(separator: "/").last.map(String.init) ?? relativePath
    return RootSearchRow(
      id: RootSearchRow.fileRowID(path: "\(root)/\(relativePath)"), kind: .file, title: basename, subtitle: relativePath,
      category: "Files", typeLabel: RootSearchResultKind.file.typeLabel, actionID: nil,
      context: .workspaceTab,
      primaryAction: RootSearchAction(
        title: "Open Preview", actionID: "file_preview.open",
        payload: ["path": .string("\(root)/\(relativePath)")], enabled: true),
      secondaryActions: [], searchableText: "\(basename) \(relativePath)",
      usageID: RootSearchRow.itemUsageID("file", root, relativePath))
  }
}
