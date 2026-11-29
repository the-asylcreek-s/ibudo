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
      if allowsViewerPaths, let nvimTarget = Self.availableNvimTarget(context),
        nvimTarget.supportedOpenModes.contains(.currentWindow)
      {
        primaryAction = Self.nvimAction(
          title: "Open in nvim - Current Window",
          path: record.absolutePath,
          mode: .currentWindow,
          paneID: nvimTarget.paneID
        )
        var nvimSecondaryActions: [RootSearchAction] = []
        if nvimTarget.supportedOpenModes.contains(.verticalSplit) {
          nvimSecondaryActions.append(
            Self.nvimAction(
              title: "Open in nvim - Vertical Split",
              path: record.absolutePath,
              mode: .verticalSplit,
              paneID: nvimTarget.paneID
            ))
        }
        if nvimTarget.supportedOpenModes.contains(.horizontalSplit) {
          nvimSecondaryActions.append(
            Self.nvimAction(
              title: "Open in nvim - Horizontal Split",
              path: record.absolutePath,
              mode: .horizontalSplit,
              paneID: nvimTarget.paneID
            ))
        }
        secondaryActions = nvimSecondaryActions + [previewAction] + commonSecondaryActions
      } else {
        primaryAction = previewAction
        let forwardedNvimActions: [RootSearchAction] = forwardedNvimPayload.map { scope in
          var payload = scope
          payload["remote_path"] = .string(record.absolutePath)
          let actions = RemoteToolRootSearchSource.nvimOpenActions(payload: payload)
          return [actions.primary] + actions.splits
        } ?? []
        secondaryActions = forwardedNvimActions + commonSecondaryActions
      }
      rows.append(
        RootSearchRow(
          id: "file:\(root.rootPath):\(record.relativePath)",
          kind: .file,
          title: record.basename,
          subtitle: record.relativePath,
          category: "Files",
          typeLabel: RootSearchResultKind.file.typeLabel,
          actionID: nil,
          context: .workspaceTab,
          shortcutLabel: nil,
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

  private static func availableNvimTarget(
    _ context: RootSearchContext
  ) -> (paneID: PaneContentID, supportedOpenModes: [NvimOpenFileMode])? {
    guard
      let pane = context.capturedActionContext.lastTerminalLikePane,
      let nvim = pane.resolvedTerminalContext?.nvim,
      nvim.status == .available
    else {
      return nil
    }
    return (pane.id, supportedOpenModes(for: nvim))
  }

  private static func supportedOpenModes(
    for nvim: NvimTerminalContextProviderSnapshot
  ) -> [NvimOpenFileMode] {
    if !nvim.supportedOpenModes.isEmpty {
      return nvim.supportedOpenModes
    }
    return nvim.nvimCapabilities.compactMap { capability in
      switch capability {
      case .openFileInCurrentWindow:
        .currentWindow
      case .openFileInVerticalSplit:
        .verticalSplit
      case .openFileInHorizontalSplit:
        .horizontalSplit
      }
    }
  }

  private static func nvimAction(
    title: String,
    path: String,
    mode: NvimOpenFileMode,
    paneID: PaneContentID
  ) -> RootSearchAction {
    RootSearchAction(
      title: title,
      actionID: "tool.nvim.open_file",
      payload: [
        "path": .string(path),
        "mode": .string(mode.rawValue),
        "pane_id": .string(paneID.rawValue),
      ],
      enabled: true
    )
  }
}
