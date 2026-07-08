import IbudoCommands
import IbudoCore
import SwiftUI

struct FileTreePanelView: View {
  let model: FileTreePanelModel
  @Binding var state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let selectEntry: (FileTreeEntryID?) -> Void

  var body: some View {
    VStack(spacing: 0) {
      FileTreePanelToolbar(
        model: model,
        refresh: { _ = dispatch(model.refreshRequest()) },
        toggleDotfiles: { _ = dispatch(model.toggleDotfilesRequest()) },
        toggleNoise: { _ = dispatch(model.toggleNoiseRequest()) }
      )

      switch model.content {
      case .message(let title, let detail):
        FileTreePanelMessage(title: title, detail: detail)
      case .rows(let limited, let totalEntryCount):
        FileTreePanelRows(
          model: model,
          state: $state,
          dispatch: dispatch,
          selectEntry: selectEntry,
          limited: limited,
          totalEntryCount: totalEntryCount
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct FileTreePanelToolbar: View {
  let model: FileTreePanelModel
  let refresh: () -> Void
  let toggleDotfiles: () -> Void
  let toggleNoise: () -> Void

  var body: some View {
    VStack(spacing: 7) {
      HStack(spacing: 8) {
        Image(systemName: "folder")
          .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
          .foregroundStyle(AppChromeStyle.secondaryText)

        VStack(alignment: .leading, spacing: 1) {
          Text(model.header?.title ?? "Files")
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .lineLimit(1)
            .help(model.header?.tooltip ?? "")

          if let sourceDetail = model.header?.sourceDetail {
            Text(sourceDetail)
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(1)
          }
        }

        Spacer(minLength: 0)

        Button(action: refresh) {
          Image(systemName: "arrow.clockwise")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh files")
        .pointingHandCursor()
      }

      HStack(spacing: 6) {
        FileTreePanelFilterButton(
          title: "Dot",
          isActive: model.state.filters.showHiddenDotfiles,
          action: toggleDotfiles
        )
        FileTreePanelFilterButton(
          title: "Noise",
          isActive: model.state.filters.showStaticNoise,
          action: toggleNoise
        )
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct FileTreePanelFilterButton: View {
  let title: String
  let isActive: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .foregroundStyle(isActive ? AppChromeStyle.selectedText : AppChromeStyle.secondaryText)
        .padding(.horizontal, 7)
        .frame(height: AppChromeStyle.smallControlHeight)
        .background(isActive ? AppChromeStyle.selectedFill : AppChromeStyle.disabledControlFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    }
    .buttonStyle(.plain)
    .pointingHandCursor()
  }
}

private struct FileTreePanelRows: View {
  let model: FileTreePanelModel
  @Binding var state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let selectEntry: (FileTreeEntryID?) -> Void
  let limited: Bool
  let totalEntryCount: Int

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if limited {
          FileTreePanelLimitRow(totalEntryCount: totalEntryCount)
        }

        ForEach(model.visibleRows) { row in
          FileTreePanelRowView(
            row: row,
            isSelected: model.selectedEntryID == row.id,
            isExpanded: model.state.expandedEntryIDs.contains(row.id),
            select: { run(state.select(rowID: row.id, model: model)) },
            primaryAction: { run(state.primaryAction(rowID: row.id, model: model)) },
            toggleExpansion: { run(state.toggleExpansion(rowID: row.id, model: model)) },
            dispatch: dispatch,
            model: model
          )
        }
      }
    }
    .focusable()
    .onKeyPress(.return) {
      state.performKeyboardIntent(
        .primaryAction,
        model: model,
        dispatch: dispatch,
        selectEntry: selectEntry
      )
      return .handled
    }
    .onKeyPress("r", phases: .down) { press in
      guard press.modifiers == .command else {
        return .ignored
      }
      state.performKeyboardIntent(
        .refresh,
        model: model,
        dispatch: dispatch,
        selectEntry: selectEntry
      )
      return .handled
    }
    .onMoveCommand { direction in
      switch direction {
      case .up:
        state.performKeyboardIntent(
          .moveUp,
          model: model,
          dispatch: dispatch,
          selectEntry: selectEntry
        )
      case .down:
        state.performKeyboardIntent(
          .moveDown,
          model: model,
          dispatch: dispatch,
          selectEntry: selectEntry
        )
      case .left:
        state.performKeyboardIntent(
          .collapseLeft,
          model: model,
          dispatch: dispatch,
          selectEntry: selectEntry
        )
      case .right:
        state.performKeyboardIntent(
          .expandRight,
          model: model,
          dispatch: dispatch,
          selectEntry: selectEntry
        )
      @unknown default:
        break
      }
    }
  }

  private func run(_ intent: FileTreePanelLocalIntent) {
    if case .selected(let entryID) = intent {
      selectEntry(entryID)
      return
    }
    guard let request = intent.actionRequest else {
      return
    }
    _ = dispatch(request)
  }
}

private struct FileTreePanelRowView: View {
  let row: FileTreePanelRow
  let isSelected: Bool
  let isExpanded: Bool
  let select: () -> Void
  let primaryAction: () -> Void
  let toggleExpansion: () -> Void
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let model: FileTreePanelModel
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 6) {
      Button(action: toggleExpansion) {
        Image(systemName: disclosureSymbol)
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(row.isContainer ? AppChromeStyle.tertiaryText : Color.clear)
          .frame(width: 12, height: 18)
      }
      .buttonStyle(.plain)
      .disabled(!row.isContainer)

      Image(systemName: row.symbolName)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(row.isContainer ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: 16)

      Text(row.entry.name)
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(isSelected ? AppChromeStyle.selectedText : AppChromeStyle.primaryText)
        .lineLimit(1)

      Spacer(minLength: 0)

      if let metadata = row.metadata {
        Text(metadata)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(1)
      }

      FileTreePanelInlineActions(
        row: row,
        model: model,
        dispatch: dispatch
      )
      .opacity(showsActions ? 1 : 0)
      .allowsHitTesting(showsActions)
      .accessibilityHidden(!showsActions)
    }
    .padding(.leading, AppChromeStyle.innerPadding + CGFloat(row.depth * 14))
    .padding(.trailing, AppChromeStyle.innerPadding)
    .frame(height: 26)
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(count: 2, perform: primaryAction)
    .onTapGesture(perform: select)
    .onHover { isHovered = $0 }
    .contextMenu {
      FileTreePanelContextMenu(row: row, model: model, dispatch: dispatch)
    }
  }

  private var disclosureSymbol: String {
    isExpanded ? "chevron.down" : "chevron.right"
  }

  private var showsActions: Bool {
    isHovered || isSelected
  }
}

private struct FileTreePanelInlineActions: View {
  let row: FileTreePanelRow
  let model: FileTreePanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    HStack(spacing: 5) {
      if !row.isContainer {
        FileTreePanelIconButton(symbolName: "doc.text.magnifyingglass", label: "Open preview") {
          _ = dispatch(model.openPreviewRequest(for: row))
        }
      }
      FileTreePanelIconButton(symbolName: "doc.on.doc", label: "Copy path") {
        _ = dispatch(model.copyPathRequest(for: row))
      }
    }
  }
}

private struct FileTreePanelContextMenu: View {
  let row: FileTreePanelRow
  let model: FileTreePanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    if !row.isContainer {
      Button("Open Preview") {
        _ = dispatch(model.openPreviewRequest(for: row))
      }
    }
    Button("Copy Path") {
      _ = dispatch(model.copyPathRequest(for: row))
    }
    Button("Copy Relative Path") {
      _ = dispatch(model.copyRelativePathRequest(for: row))
    }
    Divider()
    Button("Reveal in Finder") {
      _ = dispatch(model.revealInFinderRequest(for: row))
    }
    Button("Open Externally") {
      _ = dispatch(model.openExternallyRequest(for: row))
    }
    Divider()
    Button("Refresh") {
      _ = dispatch(model.refreshRequest(for: row.isContainer ? row : nil))
    }
  }
}

private struct FileTreePanelIconButton: View {
  let symbolName: String
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbolName)
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .frame(width: 18, height: 18)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .help(label)
    .pointingHandCursor()
  }
}

private struct FileTreePanelMessage: View {
  let title: String
  let detail: String?

  var body: some View {
    Spacer(minLength: 0)

    VStack(spacing: 5) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .multilineTextAlignment(.center)

      if let detail {
        Text(detail)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .multilineTextAlignment(.center)
          .lineLimit(3)
      }
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)

    Spacer(minLength: 0)
  }
}

private struct FileTreePanelLimitRow: View {
  let totalEntryCount: Int

  var body: some View {
    Text("\(totalEntryCount) entries limited")
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .frame(height: 26)
      .background(AppChromeStyle.disabledControlFill)
  }
}
