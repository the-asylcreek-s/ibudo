import Foundation
import IbudoCommands
import IbudoCore

struct GitPanelRow: Equatable, Identifiable, Sendable {
  let label: String
  let value: String

  var id: String {
    label
  }
}

struct GitPanelChangeRow: Equatable, Identifiable, Sendable {
  let id: String
  let path: String
  let title: String
  let detail: String?
  let status: GitFileStatus
  let statusTitle: String
  let pendingTitle: String?
  let checkboxState: GitPanelCheckboxState
  let actionIDs: [ActionID]
  let canStage: Bool
  let canUnstage: Bool

  var isPending: Bool {
    pendingTitle != nil
  }

  var statusCode: String {
    switch status {
    case .modified: "M"
    case .renamed: "R"
    case .deleted: "D"
    case .copied: "C"
    case .added, .untracked: "A"
    case .conflicted: "!"
    case .ignored: ""
    }
  }
}

enum GitPanelCheckboxState: Equatable, Sendable {
  case unchecked
  case checked
  case mixed
  case unavailable
}

struct GitPanelTreeNode: Equatable, Identifiable, Sendable {
  let id: String
  let title: String
  let row: GitPanelChangeRow?
  let children: [GitPanelTreeNode]
  let checkboxState: GitPanelCheckboxState

  var isFolder: Bool {
    row == nil
  }

  var hasPendingRows: Bool {
    if let row {
      return row.isPending
    }
    return children.contains(where: \.hasPendingRows)
  }
}

struct GitPanelSection: Equatable, Identifiable, Sendable {
  let id: String
  let title: String
  let rows: [GitPanelChangeRow]
  let tree: [GitPanelTreeNode]

  static func == (lhs: GitPanelSection, rhs: GitPanelSection) -> Bool {
    lhs.id == rhs.id && lhs.title == rhs.title && lhs.rows == rhs.rows
  }
}

struct GitPanelHistoryRow: Equatable, Identifiable, Sendable {
  let id: String
  let hash: String
  let subject: String
  let author: String
  var commitID: String? = nil
  var authorEmail: String? = nil
  let relativeTime: String?
  let absoluteTime: String?
}

struct GitPanelStashRow: Equatable, Identifiable, Sendable {
  let id: String
  let selector: String
  let subject: String
  let branch: String?
  let relativeTime: String?
  let absoluteTime: String?
  let mutationsEnabled: Bool
}

struct GitPanelStashCreateOption: Equatable, Identifiable, Sendable {
  let target: GitStashCreateTarget
  let title: String
  let availability: GitStashCreateTargetAvailability

  var id: GitStashCreateTarget { target }
  var isAvailable: Bool { availability == .available }
}
