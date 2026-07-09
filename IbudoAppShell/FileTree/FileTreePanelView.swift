import IbudoCommands
import IbudoCore
import SwiftUI

struct FileTreePanelView: View {
  let model: FileTreePanelModel
  @Binding var state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let selectEntry: (FileTreeEntryID?) -> Void
  let updateSearchQuery: (FileSearchQuery) -> Void

  var body: some View {
    VStack(spacing: 0) {
      FileTreePanelToolbar(
        model: model,
        searchQuery: $state.searchQuery,
        refresh: { _ = dispatch(model.refreshRequest()) },
        toggleDotfiles: { _ = dispatch(model.toggleDotfilesRequest()) },
        toggleNoise: { _ = dispatch(model.toggleNoiseRequest()) }
      )

      if state.hasActiveSearch {
        switch model.searchContent(for: state) {
        case .inactive:
          EmptyView()
        case .message(let title, let detail):
          FileTreePanelMessage(title: title, detail: detail)
        case .results(let limited, let totalResultCount):
          FileTreePanelSearchRows(
            model: model,
            state: state,
            dispatch: dispatch,
            limited: limited,
            totalResultCount: totalResultCount
          )
        }
      } else {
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
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: state.searchQuery) { _, _ in
      updateActiveSearchQuery()
    }
    .onChange(of: model.state.filters) { _, _ in
      updateActiveSearchQuery()
    }
    .onChange(of: model.searchReissueToken(for: state)) { _, _ in
      updateActiveSearchQuery()
    }
  }

  private func updateActiveSearchQuery() {
    guard state.hasActiveSearch else {
      return
    }
    updateSearchQuery(state.searchQueryRequest(model: model))
  }
}

private struct FileTreePanelToolbar: View {
  let model: FileTreePanelModel
  @Binding var searchQuery: String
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
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .frame(width: 12)

          TextField("Search", text: $searchQuery)
            .textFieldStyle(.plain)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.primaryText)
            .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: AppChromeStyle.smallControlHeight)
        .background(AppChromeStyle.disabledControlFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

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

private struct FileTreePanelSearchRows: View {
  let model: FileTreePanelModel
  let state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let limited: Bool
  let totalResultCount: Int

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if let label = model.searchStatusLabel(for: state) {
          FileTreePanelSearchStatusRow(label: label)
        }

        if limited {
          FileTreePanelSearchLimitRow(totalResultCount: totalResultCount)
        }

        ForEach(model.visibleSearchRows(for: state)) { row in
          FileTreePanelSearchRowView(row: row) {
            guard !row.isContainer else {
              return
            }
            _ = dispatch(model.openPreviewRequest(for: row))
          }
        }
      }
    }
  }
}

private struct FileTreePanelSearchRowView: View {
  let row: FileTreePanelSearchRow
  let primaryAction: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: row.symbolName)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(row.isContainer ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: 16)

      VStack(alignment: .leading, spacing: 1) {
        Text(row.basename)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)

        Text(row.relativePath)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(1)
      }

      Spacer(minLength: 0)

      if let metadata = row.metadata {
        Text(metadata)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .frame(height: 32)
    .contentShape(Rectangle())
    .onTapGesture(perform: primaryAction)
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
            primaryAction: { run(state.primaryAction(rowID: row.id, model: model)) },
            toggleExpansion: { run(state.toggleExpansion(rowID: row.id, model: model)) },
            dispatch: dispatch,
            model: model
          )
        }
      }
    }
    .focusable()
    .focusEffectDisabled()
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
  let primaryAction: () -> Void
  let toggleExpansion: () -> Void
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let model: FileTreePanelModel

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
    }
    .padding(.leading, AppChromeStyle.innerPadding + CGFloat(row.depth * 14))
    .padding(.trailing, AppChromeStyle.innerPadding)
    .frame(height: 26)
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(perform: primaryAction)
    .contextMenu {
      FileTreePanelContextMenu(row: row, model: model, dispatch: dispatch)
    }
  }

  private var disclosureSymbol: String {
    isExpanded ? "chevron.down" : "chevron.right"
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
      if model.hasNvimOpenActions {
        Menu("Open in nvim") {
          Button("Current Window") {
            dispatchOpenInNvim(.currentWindow)
          }
          Button("Vertical Split") {
            dispatchOpenInNvim(.verticalSplit)
          }
          Button("Horizontal Split") {
            dispatchOpenInNvim(.horizontalSplit)
          }
        }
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

  private func dispatchOpenInNvim(_ mode: NvimOpenFileMode) {
    guard let request = model.openInNvimRequest(for: row, mode: mode) else {
      return
    }
    _ = dispatch(request)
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

private struct FileTreePanelSearchStatusRow: View {
  let label: String

  var body: some View {
    Text(label)
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .frame(height: 24)
      .background(AppChromeStyle.disabledControlFill)
  }
}

private struct FileTreePanelSearchLimitRow: View {
  let totalResultCount: Int

  var body: some View {
    Text("\(totalResultCount) results limited")
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .frame(height: 24)
      .background(AppChromeStyle.disabledControlFill)
  }
}
