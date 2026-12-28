import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

enum FileTreePanelSearchLayout {
  @MainActor static var rowHeight: CGFloat { IbudoTheme.scaled(42) }
  static let textSpacing: CGFloat = 3
  static let rowSpacing: CGFloat = 4
  static let placeholderOpacity: CGFloat = 0.40
}

struct FileTreePanelSearchField: NSViewRepresentable {
  @Binding var text: String
  let blurRequestToken: Int
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onMoveSelection: (Int) -> Void

  func makeNSView(context: Context) -> NSTextField {
    let field = FileTreePanelNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.placeholderString = "Search"
    field.applyThemeStyling()
    return field
  }

  func updateNSView(_ nsView: NSTextField, context: Context) {
    context.coordinator.parent = self
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
    (nsView as? FileTreePanelNSTextField)?.applyThemeStyling()
    context.coordinator.handleBlurRequest(blurRequestToken, field: nsView)
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: FileTreePanelSearchField
    private var handledBlurRequestToken: Int
    private let resignFirstResponder: (NSTextField) -> Bool

    init(
      parent: FileTreePanelSearchField,
      resignFirstResponder: @escaping (NSTextField) -> Bool = { field in
        guard field.currentEditor() != nil, let window = field.window else {
          return false
        }
        return window.makeFirstResponder(nil)
      }
    ) {
      self.parent = parent
      self.handledBlurRequestToken = parent.blurRequestToken
      self.resignFirstResponder = resignFirstResponder
    }

    @discardableResult
    func handleBlurRequest(_ token: Int, field: NSTextField) -> Bool {
      guard token != handledBlurRequestToken else {
        return false
      }
      handledBlurRequestToken = token
      return resignFirstResponder(field)
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else {
        return
      }
      parent.text = field.stringValue
      parent.onTextChange(field.stringValue)
    }

    func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        return true
      case #selector(NSResponder.moveUp(_:)):
        parent.onMoveSelection(-1)
        return true
      case #selector(NSResponder.moveDown(_:)):
        parent.onMoveSelection(1)
        return true
      default:
        return false
      }
    }
  }
}

enum FileTreePanelSearchActivation {
  static func shouldReleaseFocus(after result: ActionDispatchResult) -> Bool {
    if case .succeeded = result {
      return true
    }
    return false
  }
}

final class FileTreePanelNSTextField: NSTextField, ThemeRefreshing {
  func refreshTheme() { applyThemeStyling() }

  func applyThemeStyling() {
    font = IbudoTheme.uiFont(size: 11, weight: .regular)
    textColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    guard let placeholder = placeholderString ?? placeholderAttributedString?.string, let font else {
      return
    }
    placeholderAttributedString = NSAttributedString(
      string: placeholder,
      attributes: [
        .font: font,
        .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(
          FileTreePanelSearchLayout.placeholderOpacity
        ),
      ]
    )
  }
}

struct FileTreePanelView: View {
  let model: FileTreePanelModel
  @Binding var state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let selectEntry: (FileTreeEntryID?) -> Void
  let updateSearchQuery: (FileTreePanelSearchIdentity, FileSearchQuery) -> Void
  @State private var searchBlurRequestToken = 0

  var body: some View {
    let searchReissueToken = model.searchReissueToken(for: state)
    VStack(spacing: 0) {
      FileTreePanelToolbar(
        model: model,
        searchQuery: $state.searchQuery,
        searchBlurRequestToken: searchBlurRequestToken,
        isKeyboardTarget: !isShowingTree,
        moveSearchSelection: moveSearchSelection,
        submitSearchSelection: submitSearchSelection,
        refresh: { _ = dispatch(model.refreshRequest()) },
        retry: { _ = dispatch(model.remoteRecoveryRequest ?? model.refreshRequest()) },
        upload: { if let request = model.uploadRequest { _ = dispatch(request) } },
        toggleDotfiles: { _ = dispatch(model.toggleDotfilesRequest()) },
        toggleNoise: { _ = dispatch(model.toggleNoiseRequest()) }
      )

      Group {
        if isShowingSearch {
          switch model.searchContent(for: state) {
          case .inactive:
            EmptyView()
          case .message(let title, let detail):
            FileTreePanelMessage(title: title, detail: detail)
          case .results(let limited, let totalResultCount):
            FileTreePanelSearchRows(
              model: model,
              state: $state,
              dispatch: dispatch,
              dispatchOpen: dispatchSearchOpen,
              limited: limited,
              totalResultCount: totalResultCount
            )
          }
        } else {
          switch model.content {
          case .message(let title, let detail):
            FileTreePanelMessage(
              title: title, detail: model.remoteRecoveryDetail ?? detail,
              recoveryRequest: model.remoteRecoveryRequest, dispatch: dispatch)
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
      .id(isShowingSearch)
      .transition(ChromeMotion.fade)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // `initial`: the panel can appear after the request.
    .onChange(of: model.revealRequest, initial: true) { _, request in
      if let request { state.handleReveal(request) }
    }
    .onChange(of: state.searchQuery) { _, _ in
      state.reconcileSearchSelection(model: model)
      // An SSH search follows its folder while it lasts, so it has to hear of its end, even when
      // the panel has moved to a local folder since.
      if !state.hasActiveSearch, let identity = model.searchSnapshot?.identity {
        updateSearchQuery(identity, state.searchQueryRequest(model: model))
      }
    }
    .task(id: searchReissueToken) {
      guard
        !Task.isCancelled,
        let searchReissueToken,
        let targetIdentity = searchReissueToken.targetIdentity
      else {
        return
      }
      updateSearchQuery(targetIdentity, searchReissueToken.query)
    }
    .onChange(of: model.visibleSearchRows(for: state).map(\.id)) { _, _ in
      state.reconcileSearchSelection(model: model)
    }
  }

  private var isShowingSearch: Bool {
    model.showsSearchField && state.hasActiveSearch
  }

  private var isShowingTree: Bool {
    guard !isShowingSearch, case .rows = model.content else { return false }
    return true
  }

  private func moveSearchSelection(_ offset: Int) {
    state.moveSearchSelection(by: offset, model: model)
  }

  private func submitSearchSelection() {
    guard let request = state.selectedSearchResultPrimaryAction(model: model) else {
      return
    }
    dispatchSearchOpen(request)
  }

  private func dispatchSearchOpen(_ request: ActionRequest) {
    let isPreview = request.id == "file_preview.open" || request.id == "file_tree.open_preview"
    guard !isPreview || model.allowsPreview else { return }
    let result = dispatch(request)
    if FileTreePanelSearchActivation.shouldReleaseFocus(after: result) {
      searchBlurRequestToken += 1
    }
  }
}

private struct FileTreePanelToolbar: View {
  let model: FileTreePanelModel
  @Binding var searchQuery: String
  let searchBlurRequestToken: Int
  let isKeyboardTarget: Bool
  let moveSearchSelection: (Int) -> Void
  let submitSearchSelection: () -> Void
  let refresh: () -> Void
  let retry: () -> Void
  let upload: () -> Void
  let toggleDotfiles: () -> Void
  let toggleNoise: () -> Void

  var body: some View {
    VStack(spacing: 7) {
      HStack(spacing: 8) {
        Image(systemName: "folder")
          .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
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

        if let failure = model.compactFailure {
          Button(action: retry) {
            Image(systemName: "exclamationmark.triangle")
              .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
          }
          .buttonStyle(.plain)
          .foregroundStyle(IbudoTheme.warning)
          .accessibilityLabel(failure.title)
          .help("\(failure.detail) Retry")
          .pointingHandCursor()
        }

        if model.uploadRequest != nil {
          Button(action: upload) {
            Image(systemName: "square.and.arrow.up")
              .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Copy Files")
          .help("Copy files to this SSH session")
          .pointingHandCursor()
        }

        Button(action: refresh) {
          Image(systemName: "arrow.clockwise")
            .symbolEffect(
              .rotate,
              options: .repeat(.continuous),
              isActive: model.isRefreshing
            )
            .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
        }
        .buttonStyle(.plain)
        .help("Refresh files")
        .accessibilityLabel("Refresh files")
        .pointingHandCursor()
      }

      HStack(spacing: 6) {
        if model.showsSearchField {
          HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
              .font(IbudoTheme.iconFont(size: 10, weight: .medium))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .frame(width: IbudoTheme.scaled(12))

            FileTreePanelSearchField(
              text: $searchQuery,
              blurRequestToken: searchBlurRequestToken,
              onTextChange: { _ in },
              onSubmit: submitSearchSelection,
              onMoveSelection: moveSearchSelection
            )
            .sidebarKeyboardTarget(isKeyboardTarget)
            .frame(height: AppChromeStyle.smallControlHeight)
          }
          .padding(.horizontal, IbudoTheme.scaled(7))
          .frame(height: AppChromeStyle.smallControlHeight)
          .background(AppChromeStyle.disabledControlFill)
          .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
        }

        FileTreePanelFilterButton(
          title: "Dot",
          tooltip: FileTreePanelFilterButton.dotfilesTooltip,
          isActive: model.state.filters.showHiddenDotfiles,
          action: toggleDotfiles
        )
        FileTreePanelFilterButton(
          title: "Noise",
          tooltip: FileTreePanelFilterButton.noiseTooltip,
          isActive: model.state.filters.showStaticNoise,
          action: toggleNoise
        )
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, IbudoTheme.scaled(8))
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct FileTreePanelSearchRows: View {
  let model: FileTreePanelModel
  @Binding var state: FileTreePanelViewState
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let dispatchOpen: (ActionRequest) -> Void
  let limited: Bool
  let totalResultCount: Int

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          if let label = model.searchStatusLabel(for: state) {
            FileTreePanelSearchStatusRow(label: label)
          }

          if limited {
            FileTreePanelSearchLimitRow(totalResultCount: totalResultCount)
          }

          LazyVStack(spacing: FileTreePanelSearchLayout.rowSpacing) {
            ForEach(model.visibleSearchRows(for: state)) { row in
              FileTreePanelSearchRowView(
                row: row,
                isSelected: state.selectedSearchResultID == row.id
              ) {
                state.selectSearchResult(row.id, model: model)
                dispatchOpen(model.primaryOpenRequest(for: row))
              }
              .id(row.id)
              .ibudoContextMenu {
                FileTreePanelSearchContextMenu.items(
                  row: row,
                  model: model,
                  dispatch: dispatch,
                  dispatchOpen: dispatchOpen
                )
              }
            }
          }
        }
      }
      .onChange(of: state.selectedSearchResultID) { _, selectedID in
        guard let selectedID else {
          return
        }
        proxy.scrollTo(selectedID, anchor: .center)
      }
    }
  }
}

@MainActor
private enum FileTreePanelSearchContextMenu {
  static func items(
    row: FileTreePanelSearchRow,
    model: FileTreePanelModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    dispatchOpen: @escaping (ActionRequest) -> Void
  ) -> [IbudoMenuItem] {
    func openInNvim(_ mode: NvimOpenFileMode) {
      guard let request = model.openInNvimRequest(for: row, mode: mode) else { return }
      dispatchOpen(request)
    }

    var result: [IbudoMenuItem] = [
      .action(title: "Open Preview", isEnabled: model.allowsPreview) {
        dispatchOpen(model.openPreviewRequest(for: row))
      }
    ]
    if model.hasNvimOpenActions {
      result.append(
        .submenu(
          title: "Open in nvim",
          items: [
            .action(title: "Current Window") { openInNvim(.currentWindow) },
            .action(title: "Vertical Split") { openInNvim(.verticalSplit) },
            .action(title: "Horizontal Split") { openInNvim(.horizontalSplit) },
          ]))
    }
    result.append(.action(title: "Copy Path") { _ = dispatch(model.copyPathRequest(for: row)) })
    result.append(
      .action(title: "Copy Relative Path") {
        _ = dispatch(model.copyRelativePathRequest(for: row))
      })
    if model.viewerPathActionsAvailable {
      result.append(.separator)
      result.append(
        .action(title: "Reveal in Finder") {
          _ = dispatch(model.revealInFinderRequest(for: row))
        })
      result.append(
        .action(title: "Open Externally") {
          _ = dispatch(model.openExternallyRequest(for: row))
        })
    }
    result.append(.separator)
    result.append(.action(title: "Refresh") { _ = dispatch(model.refreshRequest()) })
    return result
  }
}

private struct FileTreePanelSearchRowView: View {
  let row: FileTreePanelSearchRow
  let isSelected: Bool
  let primaryAction: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: row.symbolName)
        .font(IbudoTheme.iconFont(size: 12, weight: .medium))
        .foregroundStyle(row.isContainer ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: IbudoTheme.scaled(16))

      VStack(alignment: .leading, spacing: FileTreePanelSearchLayout.textSpacing) {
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
    .frame(height: FileTreePanelSearchLayout.rowHeight)
    .background(
      RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        .fill(isSelected ? AppChromeStyle.selectedFill : Color.clear)
    )
    .padding(.horizontal, 4)
    .contentShape(Rectangle())
    .onTapGesture(perform: primaryAction)
  }
}

struct FileTreePanelFilterButton: View {
  static let dotfilesTooltip = "Show dotfiles"
  static let noiseTooltip = "Show build and dependency folders"

  let title: String
  let tooltip: String
  let isActive: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .foregroundStyle(isActive ? AppChromeStyle.selectedText : AppChromeStyle.secondaryText)
        .padding(.horizontal, IbudoTheme.scaled(7))
        .frame(height: AppChromeStyle.smallControlHeight)
        .background(isActive ? AppChromeStyle.selectedFill : AppChromeStyle.disabledControlFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    }
    .buttonStyle(.plain)
    .help(tooltip)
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

  private static let topID = "file-tree-top"

  var body: some View {
    ScrollViewReader { proxy in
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
              toggleExpansion: {
                ChromeMotion.animate { run(state.toggleExpansion(rowID: row.id, model: model)) }
              },
              dispatch: dispatch,
              model: model
            )
            .id(row.id)
            .transition(ChromeMotion.fade)
          }
        }
        .id(Self.topID)
      }
      .onChange(of: state.pendingReveal, initial: true) { _, reveal in
        guard let reveal else { return }
        if let entryID = reveal.entryID {
          proxy.scrollTo(entryID)
        } else {
          proxy.scrollTo(Self.topID, anchor: .top)
        }
        state.pendingReveal = nil
      }
    }
    .focusable()
    .focusEffectDisabled()
    .sidebarKeyboardTarget()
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
        Image(systemName: "chevron.right")
          .font(IbudoTheme.iconFont(size: 9, weight: .semibold))
          .disclosureRotation(isExpanded)
          .foregroundStyle(row.isContainer ? AppChromeStyle.tertiaryText : Color.clear)
          .frame(width: IbudoTheme.scaled(12), height: IbudoTheme.scaled(18))
      }
      .buttonStyle(.plain)
      .disabled(!row.isContainer)

      Image(systemName: row.symbolName)
        .font(IbudoTheme.iconFont(size: 12, weight: .medium))
        .foregroundStyle(row.isContainer ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: IbudoTheme.scaled(16))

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
    .padding(.leading, AppChromeStyle.innerPadding + IbudoTheme.scaled(CGFloat(row.depth * 14)))
    .padding(.trailing, AppChromeStyle.innerPadding)
    .frame(height: IbudoTheme.scaled(26))
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(perform: primaryAction)
    .ibudoContextMenu {
      FileTreePanelContextMenu.items(row: row, model: model, dispatch: dispatch)
    }
  }
}

@MainActor
private enum FileTreePanelContextMenu {
  static func items(
    row: FileTreePanelRow,
    model: FileTreePanelModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult
  ) -> [IbudoMenuItem] {
    func openInNvim(_ mode: NvimOpenFileMode) {
      guard let request = model.openInNvimRequest(for: row, mode: mode) else { return }
      _ = dispatch(request)
    }

    var result: [IbudoMenuItem] = []
    if !row.isContainer {
      result.append(
        .action(title: "Open Preview", isEnabled: model.allowsPreview) {
          _ = dispatch(model.openPreviewRequest(for: row))
        })
      if model.hasNvimOpenActions {
        result.append(
          .submenu(
            title: "Open in nvim",
            items: [
              .action(title: "Current Window") { openInNvim(.currentWindow) },
              .action(title: "Vertical Split") { openInNvim(.verticalSplit) },
              .action(title: "Horizontal Split") { openInNvim(.horizontalSplit) },
            ]))
      }
    }
    result.append(.action(title: "Copy Path") { _ = dispatch(model.copyPathRequest(for: row)) })
    result.append(
      .action(title: "Copy Relative Path") {
        _ = dispatch(model.copyRelativePathRequest(for: row))
      })
    if model.viewerPathActionsAvailable {
      result.append(.separator)
      result.append(
        .action(title: "Reveal in Finder") {
          _ = dispatch(model.revealInFinderRequest(for: row))
        })
      result.append(
        .action(title: "Open Externally") {
          _ = dispatch(model.openExternallyRequest(for: row))
        })
    }
    result.append(.separator)
    result.append(
      .action(title: "Refresh") {
        _ = dispatch(model.refreshRequest(for: row.isContainer ? row : nil))
      })
    return result
  }
}

private struct FileTreePanelMessage: View {
  let title: String
  let detail: String?
  var recoveryRequest: ActionRequest? = nil
  var dispatch: ((ActionRequest) -> ActionDispatchResult)? = nil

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
          .lineLimit(4)
      }
      if let recoveryRequest {
        Button {
          _ = dispatch?(recoveryRequest)
        } label: {
          Text("Retry remote file access").font(AppChromeStyle.bodyFont(size: 12))
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("file-tree-retry-remote-access")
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
      .frame(height: IbudoTheme.scaled(26))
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
      .frame(height: IbudoTheme.scaled(24))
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
      .frame(height: IbudoTheme.scaled(24))
      .background(AppChromeStyle.disabledControlFill)
  }
}
