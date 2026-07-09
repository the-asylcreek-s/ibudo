import Foundation
import IbudoCore

public struct FileSearchRootSearchSource: Sendable {
  private let root: FileSearchRootIdentity?
  private let records: [FileSearchRecord]
  private let limit: Int

  public init(
    root: FileSearchRootIdentity?,
    records: [FileSearchRecord],
    limit: Int = FileSearchPolicy.defaultQueryLimit
  ) {
    self.root = root
    self.records = records
    self.limit = max(0, limit)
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
          primaryAction: RootSearchAction(
            title: "Open File",
            actionID: "file_preview.open",
            payload: payload,
            enabled: true
          ),
          secondaryActions: [],
          searchableText: "\(record.basename) \(record.relativePath)"
        ))
    }
    return rows
  }
}
