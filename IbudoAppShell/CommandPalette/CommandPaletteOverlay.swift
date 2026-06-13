import IbudoCommands
import SwiftUI

public struct CommandPaletteRenderModel: Equatable {
  public let sections: [RootSearchSection]
  public let indexedSections: [CommandPaletteIndexedSection]
  public let indexedRows: [CommandPaletteIndexedRow]
  public let flatRows: [RootSearchRow]
  public let selectedIndex: Int
  public let feedback: String?

  public init(sections: [RootSearchSection], selectedIndex: Int, feedback: String?) {
    self.init(
      indexedResults: CommandPaletteIndexedResults(sections: sections),
      selectedIndex: selectedIndex,
      feedback: feedback
    )
  }

  public init(
    indexedResults: CommandPaletteIndexedResults,
    selectedIndex: Int,
    feedback: String?
  ) {
    sections = indexedResults.sections
    indexedSections = indexedResults.indexedSections
    indexedRows = indexedResults.indexedRows
    flatRows = indexedResults.flatRows
    self.selectedIndex = selectedIndex
    self.feedback = feedback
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
      feedback: feedback
    )
  }

  public var selectedRow: RootSearchRow? {
    flatRows.indices.contains(selectedIndex) ? flatRows[selectedIndex] : nil
  }

  public var selectedRowID: String? {
    selectedRow?.id
  }

  public var bottomPrimaryActionTitle: String {
    selectedRow?.primaryAction.title ?? "Open"
  }

  public var bottomShortcutLabel: String? {
    selectedRow?.shortcutLabel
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
    for section in sections {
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

public struct CommandPaletteOverlay: View {
  @Bindable private var controller: CommandPaletteController

  public init(controller: CommandPaletteController) {
    self.controller = controller
  }

  public var body: some View {
    if controller.isOpen {
      GeometryReader { geometry in
        ZStack {
          Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
              controller.close()
            }

          GlassEffectContainer {
            CommandPalettePanel(controller: controller)
              .frame(width: 650)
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

private struct CommandPalettePanel: View {
  @Bindable var controller: CommandPaletteController

  var body: some View {
    VStack(spacing: 0) {
      CommandPaletteSearchField(
        text: $controller.query,
        onTextChange: controller.updateQuery,
        onSubmit: controller.runSelected,
        onEscape: controller.close,
        onMoveSelection: controller.moveSelection,
        onActions: controller.showActionPanelUnavailable
      )
      .frame(height: 58)
      .padding(.horizontal, 18)

      Divider()

      CommandPaletteRows(model: controller.renderModel) { indexedRow in
        controller.moveSelection(indexedRow.index - controller.selectedIndex)
        controller.runSelected()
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
      .frame(maxHeight: 420)
      .onAppear {
        scrollToSelectedRow(with: proxy)
      }
      .onChange(of: model.selectedRowID) {
        scrollToSelectedRow(with: proxy)
      }
    }
  }

  private func scrollToSelectedRow(with proxy: ScrollViewProxy) {
    guard let rowID = model.selectedRowID else {
      return
    }
    withAnimation(.easeOut(duration: 0.12)) {
      proxy.scrollTo(rowID, anchor: .center)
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
    .frame(height: 42)
    .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
  }
}

private struct CommandPaletteBottomBar: View {
  let model: CommandPaletteRenderModel

  var body: some View {
    HStack(spacing: 12) {
      if let feedback = model.feedback {
        Text(feedback)
          .foregroundStyle(AppChromeStyle.secondaryText)
          .lineLimit(1)
      }

      Spacer()

      Text(model.bottomPrimaryActionTitle)
        .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
        .lineLimit(1)

      if let shortcut = model.bottomShortcutLabel {
        Text(shortcut)
          .font(AppChromeStyle.bodyFont(size: 12, weight: .regular))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .lineLimit(1)
      }

      Divider()
        .frame(height: 18)

      Text(model.actionsAffordanceLabel)
        .font(AppChromeStyle.labelFont(size: 13, weight: .regular))
      Text(model.actionsShortcutLabel)
        .font(AppChromeStyle.bodyFont(size: 12, weight: .regular))
        .foregroundStyle(AppChromeStyle.secondaryText)
    }
    .padding(.horizontal, 16)
  }
}
