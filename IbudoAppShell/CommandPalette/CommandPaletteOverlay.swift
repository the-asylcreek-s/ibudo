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
  /// Row IDs can repeat, so the position is part of what the request names.
  let rowIndex: Int?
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
    if isSearching { return "Searching…" }
    return sections.lazy.compactMap(\.emptyMessage).first ?? "No results"
  }

  var selectionScrollRequest: CommandPaletteSelectionScrollRequest {
    CommandPaletteSelectionScrollRequest(
      rowID: selectedRowID, rowIndex: selectedRow == nil ? nil : selectedIndex,
      motion: selectionScrollMotion)
  }

  public var bottomPrimaryActionTitle: String {
    selectedRow?.primaryAction.title ?? "Open"
  }

  /// A disabled primary action never advertises Enter; the row's subtitle explains it instead.
  public var showsPrimaryAction: Bool {
    selectedRow?.primaryAction.enabled ?? false
  }

  public var showsTrailingPill: Bool {
    showsPrimaryAction || showsActionsAffordance
  }

  public var showsActionsAffordance: Bool {
    selectedRow?.secondaryActions.contains(where: \.isListed) ?? false
  }

  public var actionsAffordanceLabel: String {
    "Actions"
  }

  public var actionsShortcutKeys: [String] {
    ShortcutDisplayLabel.keys(for: CommandPaletteShortcuts.actions.shortcut)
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
        isSelected: filteredIndex == selectedIndex,
        isEnabled: indexedAction.element.enabled
      )
    }
  }

  public var selectedRowID: String? {
    rows.first(where: \.isSelected)?.id
  }

  var selectionScrollRequest: CommandPaletteSelectionScrollRequest {
    CommandPaletteSelectionScrollRequest(
      rowID: selectedRowID, rowIndex: rows.firstIndex(where: \.isSelected),
      motion: selectionScrollMotion)
  }
}

public struct CommandPaletteActionListRow: Equatable, Identifiable {
  public let id: String
  public let index: Int
  public let title: String
  public let isSelected: Bool
  public let isEnabled: Bool
}

@MainActor
enum CommandPaletteActionListLayout {
  static var paletteWidth: CGFloat { IbudoTheme.scaled(700) }
  /// Minimum gap kept between the palette and the window edges.
  static let windowMargin: CGFloat = 24

  /// The scaled palette width, never wider than the window minus its margins.
  static func fittedPaletteWidth(availableWidth: CGFloat) -> CGFloat {
    min(paletteWidth, max(0, availableWidth - 2 * windowMargin))
  }

  /// The action panel keeps its scaled width unless the palette is too narrow to hold it.
  static func fittedPanelWidth(paletteWidth: CGFloat) -> CGFloat {
    min(panelWidth, max(0, paletteWidth - 2 * trailingInset))
  }
  static var paletteMaxHeight: CGFloat { CommandPaletteListLayout.paletteHeight }
  static var panelWidth: CGFloat { IbudoTheme.scaled(300) }
  /// Distance from the palette bottom to the top of the floating pills.
  static var pillsClearance: CGFloat {
    CommandPaletteListLayout.pillBottomInset + CommandPaletteListLayout.pillHeight
  }
  static var pillsGap: CGFloat { IbudoTheme.scaled(8) }
  static var trailingInset: CGFloat { IbudoTheme.scaled(14) }
  static let cornerRadius: CGFloat = 14
  static let borderLineWidth: CGFloat = 1
  static var titleBandHeight: CGFloat { CommandPaletteListLayout.sectionHeaderHeight }
  static let visibleActionRowCount = 3
  static var actionRowHeight: CGFloat { CommandPaletteListLayout.rowHeight }
  static var actionsVerticalPadding: CGFloat { IbudoTheme.scaled(6) }
  static var searchFieldHeight: CGFloat { IbudoTheme.scaled(34) }
  static let searchFontSize: CGFloat = 13
  static let rowHighlightHorizontalInset: CGFloat = 10
  static let rowHighlightCornerRadius: CGFloat = 8
  static let usesGlassEffect = true

  /// Title band, action rows, divider and search field.
  static var panelMaxHeight: CGFloat {
    titleBandHeight + actionsViewportHeight + CommandPaletteListLayout.dividerHeight
      + searchFieldHeight
  }

  /// The panel ends just above the pills.
  static var topInset: CGFloat {
    paletteMaxHeight - pillsClearance - pillsGap - panelMaxHeight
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
    // Faster than `ChromeMotion.quick`: the palette is summoned from the keyboard and typed into at once.
    ZStack { paletteContent }
      .chromeAnimation(.easeOut(duration: 0.1), value: controller.isOpen)
      // Any animation that starts as the palette closes keeps all of it in the window until it ends,
      // and one that never ran left the closed palette on screen (IBD-840).
      .environment(\.chromeAnimates, controller.isOpen)
      .background(CommandPaletteKeyboardHost(controller: controller, hints: hints))
      .onChange(of: controller.isOpen) { hints.reset() }
      .onChange(of: controller.isActionListOpen) { hints.reset() }
  }

  private var hints: CommandPaletteNumberHints { .shared }

  @ViewBuilder
  private var paletteContent: some View {
    if controller.isOpen {
      GeometryReader { geometry in
        let paletteWidth = CommandPaletteActionListLayout.fittedPaletteWidth(
          availableWidth: geometry.size.width)
        ZStack {
          Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { controller.dismissFromOutsideClick() }

          GlassEffectContainer {
            ZStack(alignment: .topTrailing) {
              CommandPalettePanel(controller: controller, hints: hints)
                .frame(width: paletteWidth)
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
                .frame(
                  width: CommandPaletteActionListLayout.fittedPanelWidth(paletteWidth: paletteWidth)
                )
                .frame(maxHeight: CommandPaletteActionListLayout.panelMaxHeight)
                .background(CommandPaletteSurface())
                .padding(.top, CommandPaletteActionListLayout.topInset)
                .padding(.trailing, CommandPaletteActionListLayout.trailingInset)
                .zIndex(1)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
              }
            }
            .chromeAnimation(value: controller.isActionListOpen)
          }
          .position(
            x: geometry.size.width / 2,
            y: geometry.size.height * 0.38
          )
        }
      }
      .transition(.opacity.combined(with: .scale(scale: 0.98)))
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
        .font(AppChromeStyle.labelFont(size: 11, weight: .regular))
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
                    .font(AppChromeStyle.titleFont(size: 13, weight: .regular))
                    .lineLimit(1)
                    .opacity(row.isEnabled ? 1 : 0.45)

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
    // Inside the palette's glass container an animated insert would otherwise morph out of the palette glass.
    .glassEffectTransition(.identity)
    .contentShape(Rectangle())
    .onTapGesture {}
  }

  private func scrollToSelectedRow(with proxy: ScrollViewProxy, animated: Bool) {
    guard let rowID = model.selectedRowID else {
      return
    }
    if animated {
      ChromeMotion.animate(.easeOut(duration: 0.12)) {
        proxy.scrollTo(rowID)
      }
    } else {
      proxy.scrollTo(rowID)
    }
  }
}

private struct CommandPalettePanel: View {
  @Bindable var controller: CommandPaletteController
  let hints: CommandPaletteNumberHints

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .font(IbudoTheme.iconFont(size: 13, weight: .regular))
          .foregroundStyle(AppChromeStyle.secondaryText)

        if let scope = controller.activeScope {
          Text("\(scope.title) ›")
            .font(AppChromeStyle.labelFont(size: 12))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(AppChromeStyle.chipFill, in: RoundedRectangle(cornerRadius: 4))
            .transition(.opacity.combined(with: .move(edge: .leading)))
        }

        CommandPaletteSearchField(
          text: $controller.query,
          placeholder: controller.activeScope?.placeholder ?? "Search commands, files, branches…",
          focusRequestToken: controller.parentSearchFocusRequestToken,
          isFocusActive: controller.isOpen && !controller.isActionListOpen,
          onTextChange: controller.updateQuery,
          onSubmit: controller.runSelected,
          onEscape: controller.escape,
          onTab: controller.tab,
          onBackspaceEmpty: controller.backspaceOnEmptyQuery,
          onNavigation: { intent in
            controller.moveSelection(intent, pageStep: CommandPaletteListLayout.mainPageStep)
          },
          onActions: controller.openActionList,
          onRunRow: { controller.runRow(at: $0) }
        )
      }
      .chromeAnimation(value: controller.activeScope?.title)
      .frame(height: CommandPaletteListLayout.searchFieldHeight)
      .padding(.horizontal, 16)

      Divider()

      CommandPaletteRows(model: controller.renderModel, showsNumberHints: hints.isVisible && !controller.isActionListOpen) { indexedRow in
        controller.runRow(at: indexedRow.index, renderedRowID: indexedRow.id)
      }
    }
    .overlay(alignment: .bottom) {
      CommandPalettePills(model: controller.renderModel)
    }
    .background {
      RoundedRectangle(cornerRadius: 20, style: .continuous)
        .fill(AppChromeStyle.chromeFill)
    }
    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }
}

/// Read only when revealing the selected row; a plain class keeps scrolling from re-rendering the list.
private final class ScrollOffsetBox {
  var offset: CGFloat = 0
}

private struct CommandPaletteRows: View {
  let model: CommandPaletteRenderModel
  let showsNumberHints: Bool
  let onRun: (CommandPaletteIndexedRow) -> Void
  @State private var scrollPosition = ScrollPosition()
  @State private var scrollTracker = ScrollOffsetBox()
  /// The scroll offset snapped to `windowStep`; only rows near it are materialized.
  @State private var windowOffset: CGFloat = 0

  var body: some View {
    let window = CommandPaletteListLayout.renderedRowRange(
      offset: windowOffset, sectionRowCounts: model.indexedSections.map(\.rows.count))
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
            .font(AppChromeStyle.labelFont(size: 11, weight: .regular))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .padding(.horizontal, CommandPaletteListLayout.rowHighlightHorizontalInset + 10)
            .frame(
              maxWidth: .infinity, minHeight: CommandPaletteListLayout.sectionHeaderHeight,
              maxHeight: CommandPaletteListLayout.sectionHeaderHeight, alignment: .leading)

          let sectionStart = section.rows.first?.index ?? 0
          let sectionEnd = sectionStart + section.rows.count
          let shownStart = min(max(window.lowerBound, sectionStart), sectionEnd)
          let shownEnd = min(max(window.upperBound, sectionStart), sectionEnd)
          let hiddenAbove = shownStart - sectionStart
          let hiddenBelow = sectionEnd - shownEnd
          if hiddenAbove > 0 { rowSpacer(count: hiddenAbove) }
          ForEach(section.rows[(shownStart - sectionStart)..<(shownEnd - sectionStart)]) { indexedRow in
            Button {
              onRun(indexedRow)
            } label: {
              CommandPaletteRow(
                row: indexedRow.row,
                isSelected: indexedRow.index == model.selectedIndex,
                showsNumberHints: showsNumberHints,
                numberHint: indexedRow.index < 9 ? indexedRow.index + 1 : nil
              )
            }
            .buttonStyle(.plain)
          }
          if hiddenBelow > 0 { rowSpacer(count: hiddenBelow) }
        }
        // Lets the last row scroll clear of the floating pills.
        Color.clear.frame(height: CommandPaletteListLayout.pillBand)
      }
      .padding(.top, CommandPaletteListLayout.listTopPadding)
    }
    .scrollPosition($scrollPosition)
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, offset in
      scrollTracker.offset = offset
      let step = CommandPaletteListLayout.windowStep
      let snapped = (max(0, offset) / step).rounded(.down) * step
      if snapped != windowOffset { windowOffset = snapped }
    }
    .frame(maxHeight: CommandPaletteListLayout.resultsViewportHeight)
    .onAppear { revealSelectedRow(animated: false) }
    .onChange(of: model.selectionScrollRequest) {
      revealSelectedRow(animated: model.selectionScrollMotion.isAnimated)
    }
  }

  /// Stands in for rows outside the render window; rows have a fixed height.
  private func rowSpacer(count: Int) -> some View {
    Color.clear.frame(height: CommandPaletteListLayout.rowHeight * CGFloat(count))
  }

  private func revealSelectedRow(animated: Bool) {
    guard model.selectedRow != nil else { return }
    let target = CommandPaletteListLayout.scrollOffset(
      revealing: model.selectedIndex,
      sectionRowCounts: model.indexedSections.map(\.rows.count),
      currentOffset: scrollTracker.offset
    )
    guard target != scrollTracker.offset else { return }
    if animated {
      ChromeMotion.animate(.easeOut(duration: 0.12)) { scrollPosition.scrollTo(y: target) }
    } else {
      scrollPosition.scrollTo(y: target)
    }
  }
}
