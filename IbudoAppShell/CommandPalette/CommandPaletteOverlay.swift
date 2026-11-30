import IbudoCommands
import SwiftUI

public struct CommandPaletteSelectionScrollMotion: Equatable {
  public let sequence: Int
  public let isAnimated: Bool

  public init(sequence: Int = 0, isAnimated: Bool = false) {
    self.sequence = sequence
    self.isAnimated = isAnimated
  }
}

struct CommandPaletteSelectionScrollRequest: Equatable {
  let rowID: String?
  let motion: CommandPaletteSelectionScrollMotion
}

public struct CommandPaletteRenderModel: Equatable {
  public let sections: [RootSearchSection]
  public let indexedSections: [CommandPaletteIndexedSection]
  public let indexedRows: [CommandPaletteIndexedRow]
  public let flatRows: [RootSearchRow]
  public let selectedIndex: Int
  public let feedback: String?
  public let selectionScrollMotion: CommandPaletteSelectionScrollMotion
  public let isSearching: Bool

  public init(
    sections: [RootSearchSection],
    selectedIndex: Int,
    feedback: String?,
    selectionScrollMotion: CommandPaletteSelectionScrollMotion = .init(),
    isSearching: Bool = false
  ) {
    self.init(
      indexedResults: CommandPaletteIndexedResults(sections: sections),
      selectedIndex: selectedIndex,
      feedback: feedback,
      selectionScrollMotion: selectionScrollMotion,
      isSearching: isSearching
    )
  }

  public init(
    indexedResults: CommandPaletteIndexedResults,
    selectedIndex: Int,
    feedback: String?,
    selectionScrollMotion: CommandPaletteSelectionScrollMotion = .init(),
    isSearching: Bool = false
  ) {
    sections = indexedResults.sections
    indexedSections = indexedResults.indexedSections
    indexedRows = indexedResults.indexedRows
    flatRows = indexedResults.flatRows
    self.selectedIndex = selectedIndex
    if let note = sections.lazy.compactMap(\.note).first {
      self.feedback = feedback.map { "\(note) \($0)" } ?? note
    } else {
      self.feedback = feedback
    }
    self.selectionScrollMotion = selectionScrollMotion
    self.isSearching = isSearching
  }

  public func selecting(_ selectedIndex: Int, feedback: String?) -> CommandPaletteRenderModel {
    CommandPaletteRenderModel(
      indexedResults: CommandPaletteIndexedResults(
        sections: sections,
        indexedSections: indexedSections,
        indexedRows: indexedRows,
        flatRows: flatRows
      ),
      selectedIndex: selectedIndex,
      feedback: feedback,
      selectionScrollMotion: selectionScrollMotion,
      isSearching: isSearching
    )
  }

  public var selectedRow: RootSearchRow? {
    flatRows.indices.contains(selectedIndex) ? flatRows[selectedIndex] : nil
  }

  public var selectedRowID: String? {
    selectedRow?.id
  }

  var emptyResultsMessage: String? {
    guard flatRows.isEmpty else { return nil }
    return isSearching ? "Searching…" : "No results"
  }

  var selectionScrollRequest: CommandPaletteSelectionScrollRequest {
    CommandPaletteSelectionScrollRequest(rowID: selectedRowID, motion: selectionScrollMotion)
  }

  public var bottomPrimaryActionTitle: String {
    selectedRow?.primaryAction.title ?? "Open"
  }

  public var bottomShortcutLabel: String? {
    selectedRow?.shortcutLabel
  }

  public var showsActionsAffordance: Bool {
    selectedRow?.secondaryActions.contains { action in
      action.enabled && action.actionID != nil
    } ?? false
  }

  public var actionsAffordanceLabel: String {
    "Actions"
  }

  public var actionsShortcutLabel: String {
    CommandPaletteShortcuts.actions.displayLabel
  }
}

public struct CommandPaletteIndexedResults: Equatable {
  public let sections: [RootSearchSection]
  public let indexedSections: [CommandPaletteIndexedSection]
  public let indexedRows: [CommandPaletteIndexedRow]
  public let flatRows: [RootSearchRow]

  public init(sections: [RootSearchSection]) {
    self.sections = sections
    var nextIndex = 0
    var indexedSections: [CommandPaletteIndexedSection] = []
    var indexedRows: [CommandPaletteIndexedRow] = []
    var flatRows: [RootSearchRow] = []
    // Async search phases can publish empty sections; a bare header would flash under "No results".
    for section in sections where !section.rows.isEmpty {
      let sectionRows = section.rows.map { row in
        let indexedRow = CommandPaletteIndexedRow(index: nextIndex, row: row)
        nextIndex += 1
        indexedRows.append(indexedRow)
        flatRows.append(row)
        return indexedRow
      }
      indexedSections.append(CommandPaletteIndexedSection(title: section.title, rows: sectionRows))
    }
    self.indexedSections = indexedSections
    self.indexedRows = indexedRows
    self.flatRows = flatRows
  }

  public init(
    sections: [RootSearchSection],
    indexedSections: [CommandPaletteIndexedSection],
    indexedRows: [CommandPaletteIndexedRow],
    flatRows: [RootSearchRow]
  ) {
    self.sections = sections
    self.indexedSections = indexedSections
    self.indexedRows = indexedRows
    self.flatRows = flatRows
  }
}

public struct CommandPaletteIndexedSection: Equatable {
  public let title: String
  public let rows: [CommandPaletteIndexedRow]
}

public struct CommandPaletteIndexedRow: Equatable, Identifiable {
  public let index: Int
  public let row: RootSearchRow

  public var id: String {
    row.id
  }
}

public struct CommandPaletteActionListRenderModel: Equatable {
  public let capturedRowID: String
  public let capturedTitle: String
  public let rows: [CommandPaletteActionListRow]
  public let selectionScrollMotion: CommandPaletteSelectionScrollMotion

  public init(
    capturedRow: RootSearchRow,
    actions: [RootSearchAction],
    query: String,
    selectedIndex: Int,
    selectionScrollMotion: CommandPaletteSelectionScrollMotion = .init()
  ) {
    capturedRowID = capturedRow.id
    capturedTitle = capturedRow.title
    self.selectionScrollMotion = selectionScrollMotion
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let indexedActions = actions.enumerated().filter { _, action in
      normalizedQuery.isEmpty || action.title.lowercased().contains(normalizedQuery)
    }
    rows = indexedActions.enumerated().map { filteredIndex, indexedAction in
      CommandPaletteActionListRow(
        id:
          "\(capturedRow.id)/action/\(indexedAction.offset)/\(indexedAction.element.actionID?.rawValue ?? "none")",
        index: filteredIndex,
        title: indexedAction.element.title,
        isSelected: filteredIndex == selectedIndex
      )
    }
  }

  public var selectedRowID: String? {
    rows.first(where: \.isSelected)?.id
  }

  var selectionScrollRequest: CommandPaletteSelectionScrollRequest {
    CommandPaletteSelectionScrollRequest(rowID: selectedRowID, motion: selectionScrollMotion)
  }
}

public struct CommandPaletteActionListRow: Equatable, Identifiable {
  public let id: String
  public let index: Int
  public let title: String
  public let isSelected: Bool
}

enum CommandPaletteListLayout {
  static let rowHeight: CGFloat = 42
  static let resultsViewportHeight: CGFloat = 420
  static let mainPageStep = pageStep(
    viewportHeight: resultsViewportHeight,
    rowHeight: rowHeight
  )

  static func pageStep(viewportHeight: CGFloat, rowHeight: CGFloat) -> Int {
    max(1, Int(floor(viewportHeight / rowHeight)) - 1)
  }
}

enum CommandPaletteActionListLayout {
  static let paletteWidth: CGFloat = 650
  static let paletteMaxHeight: CGFloat = 522
  static let panelWidth: CGFloat = 360
  static let panelMaxHeight: CGFloat = 185
  static let topInset: CGFloat = 287
  static let bottomBarHeight: CGFloat = 42
  static let bottomBarGap: CGFloat = 8
  static let trailingInset: CGFloat = 14
  static let cornerRadius: CGFloat = 14
  static let borderLineWidth: CGFloat = 1
  static let titleBandHeight: CGFloat = 30
  static let visibleActionRowCount = 3
  static let actionRowHeight: CGFloat = 38
  static let actionsVerticalPadding: CGFloat = 6
  static let searchFieldHeight: CGFloat = 34
  static let searchFontSize: CGFloat = 14
  static let rowHighlightHorizontalInset: CGFloat = 10
  static let rowHighlightCornerRadius: CGFloat = 8
  static let usesGlassEffect = true

  static var leadingInset: CGFloat {
    paletteWidth - panelWidth - trailingInset
  }

  static var actionsViewportHeight: CGFloat {
    actionRowHeight * CGFloat(visibleActionRowCount) + actionsVerticalPadding
  }

  static var pageStep: Int {
    CommandPaletteListLayout.pageStep(
      viewportHeight: actionRowHeight * CGFloat(visibleActionRowCount),
      rowHeight: actionRowHeight
    )
  }
}

public struct CommandPaletteOverlay: View {
  @Bindable private var controller: CommandPaletteController

  public init(controller: CommandPaletteController) {
    self.controller = controller
  }

  public var body: some View {
    ZStack { paletteContent }
      .background(CommandPaletteKeyboardHost(controller: controller))
  }

  @ViewBuilder
  private var paletteContent: some View {
    if controller.isOpen {
      GeometryReader { geometry in
        ZStack {
          Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { controller.dismissFromOutsideClick() }

          GlassEffectContainer {
            ZStack(alignment: .topTrailing) {
              CommandPalettePanel(controller: controller)
                .frame(width: CommandPaletteActionListLayout.paletteWidth)
                // While the action list owns input, the root panel counts as outside it.
                .background { if !controller.isActionListOpen { CommandPaletteSurface() } }
                .allowsHitTesting(!controller.isActionListOpen)

              if let actionListModel = controller.actionListRenderModel {
                CommandPaletteActionListPanel(
                  model: actionListModel,
                  query: $controller.actionListQuery,
                  onTextChange: controller.updateActionListQuery,
                  onSubmit: controller.runActionListSelected,
                  onEscape: controller.closeActionListRequestingParentSearchFocus,
                  onNavigation: { intent in
                    controller.moveActionListSelection(
                      intent,
                      pageStep: CommandPaletteActionListLayout.pageStep
                    )
                  },
                  onRun: { row in
                    controller.selectActionListRow(row.index)
                    controller.runActionListSelected()
                  }
                )
                .frame(width: CommandPaletteActionListLayout.panelWidth)
                .frame(maxHeight: CommandPaletteActionListLayout.panelMaxHeight)
                .background(CommandPaletteSurface())
                .padding(.top, CommandPaletteActionListLayout.topInset)
                .padding(.trailing, CommandPaletteActionListLayout.trailingInset)
                .zIndex(1)
              }
            }
          }
          .position(
            x: geometry.size.width / 2,
            y: geometry.size.height * 0.38
          )
        }
      }
    }
  }
}

private struct CommandPaletteActionListPanel: View {
  let model: CommandPaletteActionListRenderModel
  @Binding var query: String
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onNavigation: (CommandPaletteNavigationIntent) -> Void
  let onRun: (CommandPaletteActionListRow) -> Void

  var body: some View {
    VStack(spacing: 0) {
      Text(model.capturedTitle)
        .font(AppChromeStyle.labelFont(size: 12, weight: .regular))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .frame(height: CommandPaletteActionListLayout.titleBandHeight)

      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(model.rows) { row in
              Button {
                onRun(row)
              } label: {
                HStack {
                  Text(row.title)
                    .font(AppChromeStyle.titleFont(size: 14, weight: .regular))
                    .lineLimit(1)

                  Spacer(minLength: 12)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: CommandPaletteActionListLayout.actionRowHeight)
                .background(
                  row.isSelected ? AppChromeStyle.selectedFill : Color.clear,
                  in: RoundedRectangle(
                    cornerRadius: CommandPaletteActionListLayout.rowHighlightCornerRadius,
                    style: .continuous
                  )
                )
                .padding(.horizontal, CommandPaletteActionListLayout.rowHighlightHorizontalInset)
              }
              .buttonStyle(.plain)
              .id(row.id)
            }
          }
          .padding(.vertical, CommandPaletteActionListLayout.actionsVerticalPadding / 2)
        }
        .frame(height: CommandPaletteActionListLayout.actionsViewportHeight)
        .onAppear {
          scrollToSelectedRow(with: proxy, animated: false)
        }
        .onChange(of: model.selectionScrollRequest) {
          scrollToSelectedRow(with: proxy, animated: model.selectionScrollMotion.isAnimated)
        }
      }

      Divider()

      CommandPaletteActionListSearchField(
        text: $query,
        onTextChange: onTextChange,
        onSubmit: onSubmit,
        onEscape: onEscape,
        onNavigation: onNavigation
      )
      .frame(height: CommandPaletteActionListLayout.searchFieldHeight)
      .padding(.horizontal, 14)
    }
    .frame(height: CommandPaletteActionListLayout.panelMaxHeight)
    .background(
      .regularMaterial,
      in: RoundedRectangle(
        cornerRadius: CommandPaletteActionListLayout.cornerRadius,
        style: .continuous
      )
    )
    .background {
      RoundedRectangle(
        cornerRadius: CommandPaletteActionListLayout.cornerRadius,
        style: .continuous
      )
      .fill(AppChromeStyle.chromeFill)
    }
    .overlay {
      RoundedRectangle(
        cornerRadius: CommandPaletteActionListLayout.cornerRadius,
        style: .continuous
      )
      .strokeBorder(
        AppChromeStyle.selectedStroke,
        lineWidth: CommandPaletteActionListLayout.borderLineWidth
      )
    }
    .glassEffect(
      .regular.interactive(),
      in: RoundedRectangle(
        cornerRadius: CommandPaletteActionListLayout.cornerRadius,
        style: .continuous
      )
    )
    .contentShape(Rectangle())
    .onTapGesture {}
  }

  private func scrollToSelectedRow(with proxy: ScrollViewProxy, animated: Bool) {
    guard let rowID = model.selectedRowID else {
      return
    }
    if animated {
      withAnimation(.easeOut(duration: 0.12)) {
        proxy.scrollTo(rowID)
      }
    } else {
      proxy.scrollTo(rowID)
    }
  }
}

private struct CommandPalettePanel: View {
  @Bindable var controller: CommandPaletteController

  var body: some View {
    VStack(spacing: 0) {
      CommandPaletteSearchField(
        text: $controller.query,
        focusRequestToken: controller.parentSearchFocusRequestToken,
        isFocusActive: controller.isOpen && !controller.isActionListOpen,
        onTextChange: controller.updateQuery,
        onSubmit: controller.runSelected,
        onEscape: controller.close,
        onNavigation: { intent in
          controller.moveSelection(intent, pageStep: CommandPaletteListLayout.mainPageStep)
        },
        onActions: controller.openActionList
      )
      .frame(height: 58)
      .padding(.horizontal, 18)

      Divider()

      CommandPaletteRows(model: controller.renderModel) { indexedRow in
        controller.runRow(at: indexedRow.index, renderedRowID: indexedRow.id)
      }

      Divider()

      CommandPaletteBottomBar(model: controller.renderModel)
        .frame(height: 42)
    }
    .background {
      RoundedRectangle(cornerRadius: 20, style: .continuous)
        .fill(AppChromeStyle.chromeFill)
    }
    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }
}

private struct CommandPaletteRows: View {
  let model: CommandPaletteRenderModel
  let onRun: (CommandPaletteIndexedRow) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if let message = model.emptyResultsMessage {
            Text(message)
              .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 24)
          }
          ForEach(model.indexedSections, id: \.title) { section in
            Text(section.title)
              .font(AppChromeStyle.labelFont(size: 12, weight: .regular))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .padding(.horizontal, 16)
              .padding(.top, 12)
              .padding(.bottom, 6)

            ForEach(section.rows) { indexedRow in
              Button {
                onRun(indexedRow)
              } label: {
                CommandPaletteRow(
                  row: indexedRow.row,
                  isSelected: indexedRow.index == model.selectedIndex
                )
              }
              .buttonStyle(.plain)
              .id(indexedRow.id)
            }
          }
        }
        .padding(.vertical, 6)
      }
      .frame(maxHeight: CommandPaletteListLayout.resultsViewportHeight)
      .onAppear {
        scrollToSelectedRow(with: proxy)
      }
      .onChange(of: model.selectionScrollRequest) {
        scrollToSelectedRow(with: proxy, animated: model.selectionScrollMotion.isAnimated)
      }
    }
  }

  private func scrollToSelectedRow(with proxy: ScrollViewProxy, animated: Bool = false) {
    guard let rowID = model.selectedRowID else {
      return
    }
    if animated {
      withAnimation(.easeOut(duration: 0.12)) {
        proxy.scrollTo(rowID)
      }
    } else {
      proxy.scrollTo(rowID)
    }
  }
}

private struct CommandPaletteRow: View {
  let row: RootSearchRow
  let isSelected: Bool

  var body: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(row.title)
          .font(AppChromeStyle.titleFont(size: 14, weight: .regular))
          .lineLimit(1)

        if let subtitle = row.subtitle {
          Text(subtitle)
            .font(AppChromeStyle.bodyFont(size: 12))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .lineLimit(1)
        }
      }

      Spacer(minLength: 12)

      Text(row.typeLabel)
        .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
    }
    .padding(.horizontal, 16)
    .frame(height: CommandPaletteListLayout.rowHeight)
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
  }
}

private struct CommandPaletteBottomBar: View {
  let model: CommandPaletteRenderModel

  var body: some View {
    HStack(spacing: 12) {
      if let feedback = model.feedback {
        Text(feedback)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .lineLimit(1)
      }

      Spacer()

      if model.selectedRow != nil {
        Text(model.bottomPrimaryActionTitle)
          .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
          .lineLimit(1)
      }

      if let shortcut = model.bottomShortcutLabel {
        Text(shortcut)
          .font(AppChromeStyle.bodyFont(size: 12, weight: .regular))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .lineLimit(1)
      }

      if model.showsActionsAffordance {
        Divider()
          .frame(height: 18)

        Text(model.actionsAffordanceLabel)
          .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
        Text(model.actionsShortcutLabel)
          .font(AppChromeStyle.bodyFont(size: 12, weight: .regular))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
    }
    .padding(.horizontal, 16)
  }
}
