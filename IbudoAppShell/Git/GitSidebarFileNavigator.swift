import IbudoCore
import SwiftUI

struct GitSidebarFileNavigator: View {
  let rows: [GitPanelChangeRow]
  let selectedPath: String?
  let statistics: [String: DiffStats]
  let isEnabled: Bool
  let select: (String) -> Void
  @State private var filter = ""

  private var nodes: [GitPanelTreeNode] {
    GitPanelModel.treeNodes(rows: rows.filter {
      filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter)
    })
  }

  var body: some View {
    VStack(spacing: 0) {
      TextField("Filter files…", text: $filter)
        .textFieldStyle(.roundedBorder)
        .padding(8)
      List {
        ForEach(nodes) { node in
          GitSidebarNavigatorNode(node: node, selectedPath: selectedPath,
            statistics: statistics, select: select)
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)
      .overlay {
        if nodes.isEmpty {
          Text("No matching files")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      }
      .disabled(!isEnabled)
    }
  }
}

private struct GitSidebarNavigatorNode: View {
  let node: GitPanelTreeNode
  let selectedPath: String?
  let statistics: [String: DiffStats]
  let select: (String) -> Void
  @State private var isExpanded = true

  var body: some View {
    if let row = node.row {
      Button { select(row.path) } label: {
        HStack(spacing: 4) {
          GitSidebarStatusBadge(row: row)
          Text(node.title).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          if let stats = statistics[row.path] {
            Text("+\(stats.additions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
            Text("−\(stats.deletions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        }
        .font(AppChromeStyle.bodyFont(size: 10))
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .listRowBackground(row.path == selectedPath ? IbudoTheme.accent.opacity(0.15) : Color.clear)
      .help(row.path)
      .accessibilityLabel("Show diff for \(row.path)")
    } else {
      DisclosureGroup(isExpanded: $isExpanded) {
        ForEach(node.children) { child in
          GitSidebarNavigatorNode(node: child, selectedPath: selectedPath,
            statistics: statistics, select: select)
        }
      } label: {
        Text(node.title).font(AppChromeStyle.bodyFont(size: 11))
          .lineLimit(1).truncationMode(.middle)
      }
    }
  }
}

struct GitSidebarStatusBadge: View {
  let row: GitPanelChangeRow

  private var color: Color {
    let index: Int
    switch row.status {
    case .modified: index = 11
    case .added, .untracked, .copied: index = 10
    case .deleted, .conflicted: index = 9
    case .renamed: index = 12
    case .ignored: index = 8
    }
    return Color(hex: IbudoTheme.paletteHex(at: index))
  }

  var body: some View {
    Text(row.statusCode)
      .font(.system(size: 9, weight: .semibold, design: .monospaced))
      .foregroundStyle(color)
      .frame(width: 16, height: 16)
      .background(color.opacity(0.28), in: RoundedRectangle(cornerRadius: 3))
      .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(color.opacity(0.55), lineWidth: 1) }
      .accessibilityLabel(row.statusTitle)
  }
}
