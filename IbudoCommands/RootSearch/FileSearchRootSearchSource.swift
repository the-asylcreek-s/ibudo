import Foundation
import IbudoCore

public struct FileSearchRootSearchSource: Sendable {
  private let root: FileSearchRootIdentity?
  private let records: [FileSearchRecord]
  private let limit: Int
  private let allowsViewerPaths: Bool
  private let forwardedNvimPayload: [String: ActionPayload]?

  public init(
    root: FileSearchRootIdentity?,
    records: [FileSearchRecord],
    limit: Int = FileSearchPolicy.defaultQueryLimit,
    allowsViewerPaths: Bool = true,
    forwardedNvimPayload: [String: ActionPayload]? = nil
  ) {
    self.root = root
    self.records = records
    self.limit = max(0, limit)
    self.allowsViewerPaths = allowsViewerPaths
    self.forwardedNvimPayload = forwardedNvimPayload
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let root else {
      return []
    }

    var rows: [RootSearchRow] = []
    rows.reserveCapacity(min(limit, records.count))
    for record in records {
      guard rows.count < limit else {
        break
      }
      guard record.rootPath == root.rootPath, record.kind == .file else {
        continue
      }

      let payload: [String: ActionPayload] = [
        "path": .string(record.absolutePath),
        "root_path": .string(root.rootPath),
      ]
      let previewAction = RootSearchAction(
        title: "Open Preview",
        actionID: "file_preview.open",
        payload: payload,
        enabled: true
      )
      var commonSecondaryActions = [
        RootSearchAction(
          title: "Copy Path",
          actionID: "file_tree.copy_path",
          payload: ["path": .string(record.absolutePath)],
          enabled: true
        ),
        RootSearchAction(
          title: "Copy Relative Path",
          actionID: "file_tree.copy_relative_path",
          payload: payload,
          enabled: true
        ),
      ]
      if allowsViewerPaths {
        commonSecondaryActions += [
          RootSearchAction(
            title: "Reveal in Finder",
            actionID: "file_tree.reveal_in_finder",
            payload: ["path": .string(record.absolutePath)],
            enabled: true
          ),
          RootSearchAction(
            title: "Open Externally",
            actionID: "file_tree.open_externally",
            payload: ["path": .string(record.absolutePath)],
            enabled: true
          ),
        ]
      }
      let primaryAction: RootSearchAction
      let secondaryActions: [RootSearchAction]
      if let scope = forwardedNvimPayload {
        var nvimPayload = scope
        nvimPayload["remote_path"] = .string(record.absolutePath)
        let actions = RemoteToolRootSearchSource.nvimOpenActions(payload: nvimPayload)
        primaryAction = actions.primary
        secondaryActions = actions.splits + [previewAction] + commonSecondaryActions
      } else {
        primaryAction = previewAction
        secondaryActions = commonSecondaryActions
      }
      rows.append(
        RootSearchRow(
          id: RootSearchRow.fileRowID(path: record.absolutePath),
          kind: .file,
          title: record.basename,
          subtitle: record.relativePath,
          category: "Files",
          typeLabel: RootSearchResultKind.file.typeLabel,
          actionID: nil,
          context: .workspaceTab,
          primaryAction: primaryAction,
          secondaryActions: secondaryActions,
          searchableText: "\(record.basename) \(record.relativePath)",
          usageID: Self.usageID(for: record)
        ))
    }
    return rows
  }

  public static func usageID(for record: FileSearchRecord) -> ActionID {
    RootSearchRow.itemUsageID("file", record.rootPath, record.relativePath)
  }
}
