import IbudoCommands
import IbudoCore

struct GitPanelVisibleSectionRow: Equatable, Sendable {
  let id: String
  let title: String
  let count: Int
  let isExpanded: Bool
  let addsTopSpacing: Bool
}

struct GitPanelVisibleFolderRow: Equatable, Sendable {
  let id: String
  let path: String
  let title: String
  let depth: Int
  let isExpanded: Bool
  let checkboxState: GitPanelCheckboxState
  let checkboxRequest: ActionRequest?
}

struct GitPanelVisibleFileRow: Equatable, Sendable {
  let id: String
  let title: String
  let depth: Int
  let row: GitPanelChangeRow
  let checkboxState: GitPanelCheckboxState
  let checkboxRequest: ActionRequest?
  let openRequest: ActionRequest?
}

enum GitPanelVisibleTreeRow: Equatable, Identifiable, Sendable {
  case section(GitPanelVisibleSectionRow)
  case folder(GitPanelVisibleFolderRow)
  case file(GitPanelVisibleFileRow)

  var id: String {
    switch self {
    case .section(let row): row.id
    case .folder(let row): row.id
    case .file(let row): row.id
    }
  }

  var depth: Int {
    switch self {
    case .section: 0
    case .folder(let row): row.depth
    case .file(let row): row.depth
    }
  }
}

enum GitPanelVisibleTreeProjection {
  static func navigatorRows(
    rows: [GitPanelChangeRow], collapsedFolderIDs: Set<String>
  ) -> [GitPanelVisibleTreeRow] {
    let section = GitPanelSection(id: "navigator", title: "", rows: rows,
      tree: GitPanelModel.treeNodes(rows: rows))
    let expanded = expansionDefaults(sections: [section], expandedNodeIDs: nil)
      .subtracting(collapsedFolderIDs)
    return Array(Self.rows(sections: [section], expandedNodeIDs: expanded,
      checkboxRequest: { _, _ in nil }, openRequest: { _ in nil }).dropFirst())
  }

  static func expansionDefaults(
    sections: [GitPanelSection],
    expandedNodeIDs: Set<String>?
  ) -> Set<String> {
    guard expandedNodeIDs == nil else {
      return []
    }
    return Set(sections.map { "section:\($0.id)" })
      .union(
        sections.flatMap { section in
          expandableNodeIDs(in: section.tree, sectionID: section.id)
        }
      )
  }

  static func rows(
    sections: [GitPanelSection],
    expandedNodeIDs: Set<String>?,
    checkboxRequest: (GitPanelTreeNode, String) -> ActionRequest?,
    openRequest: (GitPanelChangeRow) -> ActionRequest?
  ) -> [GitPanelVisibleTreeRow] {
    var visibleRows: [GitPanelVisibleTreeRow] = []
    for (index, section) in sections.enumerated() {
      let sectionNodeID = "section:\(section.id)"
      let sectionIsExpanded = isExpanded(sectionNodeID, expandedNodeIDs: expandedNodeIDs)
      visibleRows.append(
        .section(
          GitPanelVisibleSectionRow(
            id: sectionNodeID,
            title: section.title,
            count: section.rows.count,
            isExpanded: sectionIsExpanded,
            addsTopSpacing: index > 0
          )
        )
      )
      guard sectionIsExpanded else {
        continue
      }
      append(
        section.tree,
        sectionID: section.id,
        depth: 0,
        expandedNodeIDs: expandedNodeIDs,
        checkboxRequest: checkboxRequest,
        openRequest: openRequest,
        to: &visibleRows
      )
    }
    return visibleRows
  }

  private static func append(
    _ nodes: [GitPanelTreeNode],
    sectionID: String,
    depth: Int,
    expandedNodeIDs: Set<String>?,
    checkboxRequest: (GitPanelTreeNode, String) -> ActionRequest?,
    openRequest: (GitPanelChangeRow) -> ActionRequest?,
    to visibleRows: inout [GitPanelVisibleTreeRow]
  ) {
    for node in nodes {
      if let row = node.row {
        visibleRows.append(
          .file(
            GitPanelVisibleFileRow(
              id: row.path,
              title: node.title,
              depth: depth,
              row: row,
              checkboxState: node.checkboxState,
              checkboxRequest: checkboxRequest(node, sectionID),
              openRequest: openRequest(row)
            )
          )
        )
        continue
      }

      let folderNodeID = folderNodeID(path: node.id, sectionID: sectionID)
      let folderIsExpanded = isExpanded(folderNodeID, expandedNodeIDs: expandedNodeIDs)
      visibleRows.append(
        .folder(
          GitPanelVisibleFolderRow(
            id: folderNodeID,
            path: node.id,
            title: node.title,
            depth: depth,
            isExpanded: folderIsExpanded,
            checkboxState: node.checkboxState,
            checkboxRequest: checkboxRequest(node, sectionID)
          )
        )
      )
      guard folderIsExpanded else {
        continue
      }
      append(
        node.children,
        sectionID: sectionID,
        depth: depth + 1,
        expandedNodeIDs: expandedNodeIDs,
        checkboxRequest: checkboxRequest,
        openRequest: openRequest,
        to: &visibleRows
      )
    }
  }

  private static func isExpanded(_ id: String, expandedNodeIDs: Set<String>?) -> Bool {
    expandedNodeIDs?.contains(id) ?? true
  }

  private static func expandableNodeIDs(
    in nodes: [GitPanelTreeNode],
    sectionID: String
  ) -> [String] {
    nodes.reduce(into: []) { result, node in
      guard node.isFolder else {
        return
      }
      result.append(folderNodeID(path: node.id, sectionID: sectionID))
      result.append(contentsOf: expandableNodeIDs(in: node.children, sectionID: sectionID))
    }
  }

  private static func folderNodeID(path: String, sectionID: String) -> String {
    "folder:\(sectionID):\(path)"
  }
}

extension GitPanelModel {
  var visibleTreeRows: [GitPanelVisibleTreeRow] {
    GitPanelVisibleTreeProjection.rows(
      sections: sections,
      expandedNodeIDs: expandedNodeIDs,
      checkboxRequest: checkboxRequest,
      openRequest: { request(for: $0, actionID: "git.open_changes") }
    )
  }
}
