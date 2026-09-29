import IbudoCore
import SwiftUI

public enum GitPanelRepositoryStatus: Sendable, Equatable {
  case unknown, clean, conflicted, deleted, modified, added

  public init(workingTree: GitWorkingTreeSnapshot) {
    let files = workingTree.changedFiles.filter { $0.status != .ignored }
    if workingTree.hasConflicts { self = .conflicted }
    else if workingTree.statusBuckets.contains(.deleted)
      || files.contains(where: { $0.status == .deleted || $0.stagedState == .deleted || $0.unstagedState == .deleted }) {
      self = .deleted
    } else if files.contains(where: {
      $0.status == .modified || $0.stagedState == .modified || $0.unstagedState == .modified
    }) { self = .modified }
    else if !files.isEmpty { self = .added }
    else { self = .clean }
  }

  var title: String {
    switch self {
    case .unknown: "Status unavailable"
    case .clean: "Clean"
    case .conflicted: "Conflicts"
    case .deleted: "Deleted files"
    case .modified: "Modified files"
    case .added: "Added files"
    }
  }

  var symbol: String? {
    switch self {
    case .unknown: "questionmark"
    case .clean: nil
    case .conflicted: "exclamationmark.triangle.fill"
    case .deleted: "minus"
    case .modified, .added: "circle.fill"
    }
  }

  var color: Color {
    switch self {
    case .unknown, .clean: AppChromeStyle.tertiaryText
    case .conflicted, .deleted: Color(hex: IbudoTheme.paletteHex(at: 9))
    case .modified, .added: IbudoTheme.selectedText
    }
  }
}
