import IbudoCore
import SwiftUI

struct GitSidebarFileNavigator: View {
  let rows: [GitPanelChangeRow]
  let selectedPath: String?
  let statistics: [String: DiffStats]
  let reviewedPaths: Set<String>
  let isEnabled: Bool
  let select: (String) -> Void
  var filterBinding: Binding<String>?
  @State private var filter = ""
  @State private var collapsedFolderIDs: Set<String> = []

  private var visibleRows: [GitPanelVisibleTreeRow] {
    GitPanelVisibleTreeProjection.navigatorRows(
      rows: rows.filter { searchText.isEmpty || $0.path.localizedCaseInsensitiveContains(searchText) },
      collapsedFolderIDs: collapsedFolderIDs)
  }

  private var searchText: String { filterBinding?.wrappedValue ?? filter }

  var body: some View {
    VStack(spacing: 0) {
      TextField("Filter files…", text: filterBinding ?? $filter)
        .textFieldStyle(.roundedBorder)
        .font(AppChromeStyle.bodyFont(size: 11))
        .padding(8)
      List {
        ForEach(visibleRows) { row in
          GitSidebarNavigatorRow(item: row, selectedPath: selectedPath,
            statistics: statistics, reviewedPaths: reviewedPaths, select: select, toggleFolder: { id in
              if !collapsedFolderIDs.insert(id).inserted { collapsedFolderIDs.remove(id) }
            })
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)
      .chromeAnimation(value: collapsedFolderIDs)
      .overlay {
        if visibleRows.isEmpty {
          Text("No matching files")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      }
      .disabled(!isEnabled)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
  }
}

private struct GitSidebarNavigatorRow: View {
  let item: GitPanelVisibleTreeRow
  let selectedPath: String?
  let statistics: [String: DiffStats]
  let reviewedPaths: Set<String>
  let select: (String) -> Void
  let toggleFolder: (String) -> Void

  var body: some View {
    Button {
      switch item {
      case .file(let file): select(file.row.path)
      case .folder(let folder): toggleFolder(folder.id)
      case .section: break
      }
    } label: {
      HStack(spacing: 4) {
        switch item {
        case .file(let file):
          GitSidebarStatusBadge(row: file.row)
          Text(file.title).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          if reviewedPaths.contains(file.row.path) {
            Image(systemName: "eye.fill").foregroundStyle(IbudoTheme.accent)
              .help("Viewed")
          }
          if let stats = statistics[file.row.path] {
            Text("+\(stats.additions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 14)))
            Text("−\(stats.deletions)")
              .foregroundStyle(Color(hex: IbudoTheme.paletteHex(at: 9)))
          }
        case .folder(let folder):
          Image(systemName: "chevron.right")
            .font(IbudoTheme.iconFont(size: 9))
            .disclosureRotation(folder.isExpanded)
            .frame(width: 12)
          Text(folder.title).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
        case .section: EmptyView()
        }
      }
      .font(AppChromeStyle.bodyFont(size: 10))
      .padding(.vertical, 4)
      .padding(.leading, CGFloat(item.depth) * 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .listRowBackground(isSelected ? IbudoTheme.accent.opacity(0.15) : Color.clear)
    .help(path)
    .accessibilityLabel(accessibilityLabel)
  }

  private var isSelected: Bool {
    if case .file(let file) = item { return file.row.path == selectedPath }
    return false
  }

  private var path: String {
    switch item {
    case .file(let file): file.row.path
    case .folder(let folder): folder.path
    case .section: ""
    }
  }

  private var accessibilityLabel: String {
    switch item {
    case .file: "Show diff for \(path)\(reviewedPaths.contains(path) ? ", viewed" : "")"
    case .folder(let folder): "\(folder.isExpanded ? "Collapse" : "Expand") folder \(path)"
    case .section: ""
    }
  }
}

struct GitSidebarStatusBadge: View {
  let row: GitPanelChangeRow

  private var color: Color {
    let index: Int
    switch row.status {
    case .modified: index = 11
    case .added, .untracked: index = 10
    case .deleted, .conflicted: index = 9
    case .renamed, .copied: index = 12
    case .ignored: index = 8
    }
    return Color(hex: IbudoTheme.paletteHex(at: index))
  }

  var body: some View {
    Text(row.statusCode)
      .font(AppChromeStyle.labelFont(size: 9, weight: .semibold))
      .foregroundStyle(color)
      .frame(width: 16, height: 16)
      .background(color.opacity(0.28), in: RoundedRectangle(cornerRadius: 3))
      .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(color.opacity(0.55), lineWidth: 1) }
      .accessibilityLabel(row.statusTitle)
  }
}
