import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage

extension ServerSessionSnapshot {
  init(rows: SessionRowSnapshot) {
    self.init(
      windows: rows.windows.map {
        Window(
          id: $0.id, selectedWorkspaceID: $0.selectedWorkspaceID, payload: $0.payload,
          updatedAt: ISO8601Timestamp.string(from: $0.updatedAt))
      },
      workspaces: rows.workspaces.map {
        Workspace(
          id: $0.id, windowID: $0.windowID, position: $0.position, payload: $0.payload,
          updatedAt: ISO8601Timestamp.string(from: $0.updatedAt))
      },
      workspaceTabs: rows.workspaceTabs.map {
        WorkspaceTab(
          id: $0.id, windowID: $0.windowID, workspaceID: $0.workspaceID, position: $0.position,
          payload: $0.payload, updatedAt: ISO8601Timestamp.string(from: $0.updatedAt))
      },
      paneTabs: rows.paneTabs.map {
        PaneTab(
          id: $0.id, workspaceTabID: $0.workspaceTabID, position: $0.position, kind: $0.kind,
          payload: $0.payload, updatedAt: ISO8601Timestamp.string(from: $0.updatedAt))
      },
      layoutSnapshots: rows.layoutSnapshots.map {
        Layout(
          workspaceTabID: $0.workspaceTabID, layoutVersion: $0.layoutVersion, payload: $0.payload,
          updatedAt: ISO8601Timestamp.string(from: $0.updatedAt))
      })
  }

  var storageRows: SessionRowSnapshot {
    let epoch = Date(timeIntervalSince1970: 0)
    func date(_ timestamp: String) -> Date {
      ISO8601Timestamp.date(from: timestamp) ?? epoch
    }

    let windows = windows.map {
      SessionWindowRow(
        id: $0.id, selectedWorkspaceID: $0.selectedWorkspaceID, payload: $0.payload,
        updatedAt: date($0.updatedAt))
    }
    let workspaces = workspaces.map {
      SessionWorkspaceRow(
        id: $0.id, windowID: $0.windowID, position: $0.position, payload: $0.payload,
        updatedAt: date($0.updatedAt))
    }
    let workspaceTabs = workspaceTabs.map {
      SessionWorkspaceTabRow(
        id: $0.id, windowID: $0.windowID, workspaceID: $0.workspaceID, position: $0.position,
        payload: $0.payload, updatedAt: date($0.updatedAt))
    }
    let paneTabs = paneTabs.map {
      SessionPaneTabRow(
        id: $0.id, workspaceTabID: $0.workspaceTabID, position: $0.position, kind: $0.kind,
        payload: $0.payload, updatedAt: date($0.updatedAt))
    }
    let layouts = layoutSnapshots.map {
      SessionLayoutSnapshotRow(
        workspaceTabID: $0.workspaceTabID, layoutVersion: $0.layoutVersion, payload: $0.payload,
        updatedAt: date($0.updatedAt))
    }
    let timestamps =
      windows.map(\.updatedAt) + workspaces.map(\.updatedAt) + workspaceTabs.map(\.updatedAt)
      + paneTabs.map(\.updatedAt) + layouts.map(\.updatedAt)
    return SessionRowSnapshot(
      windows: windows, workspaces: workspaces, workspaceTabs: workspaceTabs, paneTabs: paneTabs,
      layoutSnapshots: layouts, updatedAt: timestamps.max() ?? epoch)
  }
}

extension SessionRowBatch {
  init(_ batch: ServerSessionEvent.Batch) {
    let rows = batch.upserts.storageRows
    self.init(
      sequence: batch.sequence, sessionRevision: batch.sessionRevision, windows: rows.windows,
      workspaces: rows.workspaces, workspaceTabs: rows.workspaceTabs, paneTabs: rows.paneTabs,
      layoutSnapshots: rows.layoutSnapshots,
      deletes: batch.deletes.map { SessionRowKey(table: SessionTable($0.table), id: $0.id) })
  }
}

extension SessionTable {
  fileprivate init(_ table: ServerSessionEvent.Table) {
    switch table {
    case .windows: self = .windows
    case .workspaces: self = .workspaces
    case .workspaceTabs: self = .workspaceTabs
    case .paneTabs: self = .paneTabs
    case .layouts: self = .layoutSnapshots
    }
  }
}
