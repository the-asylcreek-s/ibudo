import IbudoCommands
import IbudoCore
import SwiftUI

struct WorkspaceSwitcherView: View {
  let model: WorkspaceSwitcherModel
  let dispatchAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchRemoteAction:
    ((WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)?
  @State private var state = WorkspaceSwitcherViewState()
  @State private var isHovered = false
  @State private var renameItem: WorkspaceSwitcherItem?
  @State private var renameText = ""

  init(
    model: WorkspaceSwitcherModel,
    dispatchRemoteAction: (
      (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult
    )? = nil,
    dispatchAction: @escaping (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
    self.dispatchRemoteAction = dispatchRemoteAction
  }

  var body: some View {
    Button {
      state.isPopoverPresented.toggle()
    } label: {
      HStack(spacing: AppChromeStyle.workspaceSwitcherItemSpacing) {
        if model.selectedItem != nil || model.selectedSection.id != model.local.id {
          WorkspaceSwitcherChip(index: model.selectedItem?.index, style: model.chipStyle)
        }
        Text(model.selectedItem?.name ?? "Workspace")
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .frame(width: AppChromeStyle.workspaceSwitcherChevronWidth)
      }
      .font(AppChromeStyle.labelFont(size: 12))
      .foregroundStyle(AppChromeStyle.primaryText)
      .padding(.horizontal, AppChromeStyle.workspaceSwitcherHorizontalPadding)
      .frame(
        width: AppChromeStyle.workspaceSwitcherMaximumWidth,
        height: AppChromeStyle.tabStripHeight
      )
      .contentShape(Rectangle())
    }
    .accessibilityLabel(model.closedButtonAccessibilityTitle)
    .buttonStyle(.plain)
    .background(isHovered ? AppChromeStyle.selectedTabFill : Color.clear)
    .onHover { isHovered = $0 }
    .pointingHandCursor()
    .popover(isPresented: $state.isPopoverPresented, arrowEdge: .bottom) {
      WorkspaceSwitcherMenu(
        model: model,
        activate: activate,
        rename: { item in
          renameItem = item
          renameText = item.name
          state.beginRename(item)
        },
        delete: { item in
          dispatchDelete(item.id, graphID: item.graphID, confirmation: .none)
        },
        dismiss: { state.isPopoverPresented = false }
      )
    }
    .sheet(item: $renameItem) { item in
      VStack(spacing: 12) {
        TextField("Workspace name", text: $renameText)
          .textFieldStyle(.roundedBorder)

        HStack {
          Spacer(minLength: 0)
          Button("Cancel") {
            state.cancelRename()
            renameItem = nil
          }
          .keyboardShortcut(.cancelAction)
          Button("Rename") {
            submitRename(item)
          }
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
      .frame(width: 280)
    }
    .sheet(item: $state.confirmation) { pending in
      VStack(spacing: 12) {
        Text(pending.prompt.title)
          .font(AppChromeStyle.titleFont(size: 13))
        Text(pending.prompt.message)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .multilineTextAlignment(.center)

        HStack {
          Button("Cancel") {
            state.confirmation = nil
          }
          .keyboardShortcut(.cancelAction)
          Spacer(minLength: 0)
          Button("Delete") {
            dispatchDelete(
              pending.workspace,
              graphID: pending.graphID,
              confirmation: .confirmed(pending.prompt.id)
            )
          }
        }
      }
      .padding(16)
      .frame(width: 300)
    }
  }

  private func activate(_ action: WorkspaceSwitcherAction) {
    let result = perform(action)
    switch action {
    case .select:
      state.finishSelect(result)
    case .create, .addServer:
      state.finishCreate(result)
    case .retry, .rename, .delete:
      break
    }
  }

  private func submitRename(_ item: WorkspaceSwitcherItem) {
    let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    state.finishRename(perform(.rename(item.id, name: name, graphID: item.graphID)))
    if state.renamingWorkspaceID == nil {
      renameItem = nil
    }
  }

  private func dispatchDelete(
    _ workspace: ServerResourceReference,
    graphID: UUID?,
    confirmation: ActionDispatchConfirmation
  ) {
    state.finishDelete(
      workspace: workspace,
      graphID: graphID,
      result: perform(.delete(workspace, graphID: graphID), confirmation: confirmation)
    )
  }

  private func perform(
    _ action: WorkspaceSwitcherAction,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    model.perform(
      action, confirmation: confirmation,
      dispatchRemote: dispatchRemoteAction, dispatchLocal: dispatchAction
    )
  }
}

enum WorkspaceSwitcherChipStyle: Equatable {
  case local
  case filled(RemoteServerColor?)
  case outlined(RemoteServerColor?)
}

extension WorkspaceSwitcherModel {
  var chipStyle: WorkspaceSwitcherChipStyle {
    if selectedSection.id == local.id { return .local }
    let color = selectedSection.color
    return selectedSection.status == .connected ? .filled(color) : .outlined(color)
  }
}

private struct WorkspaceSwitcherChip: View {
  let index: Int?
  let style: WorkspaceSwitcherChipStyle

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
    Text(index.map(String.init) ?? "")
      .foregroundStyle(textColor)
      .frame(
        width: AppChromeStyle.workspaceSwitcherIndexWidth,
        height: AppChromeStyle.workspaceSwitcherIndexWidth
      )
      .background(fill, in: shape)
      .overlay {
        if case .outlined(let color) = style {
          shape.strokeBorder(
            color?.swiftUIColor ?? AppChromeStyle.secondaryText,
            style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
      }
      .accessibilityHidden(true)
  }

  private var fill: Color {
    switch style {
    case .local: AppChromeStyle.disabledControlFill
    case .filled(let color): color?.swiftUIColor ?? AppChromeStyle.disabledControlFill
    case .outlined: .clear
    }
  }

  private var textColor: Color {
    switch style {
    case .local, .filled(nil): AppChromeStyle.tertiaryText
    case .filled(.some(let color)): color.usesDarkText ? .black : .white
    case .outlined: AppChromeStyle.secondaryText
    }
  }
}

private struct WorkspaceSwitcherRow: View {
  let item: WorkspaceSwitcherItem
  let isHighlighted: Bool
  let serverAccessibilityTitle: String
  let select: () -> Void
  let rename: () -> Void
  let delete: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Button(action: select) {
        HStack(spacing: 8) {
          Text("\(item.index)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .frame(width: 18, alignment: .trailing)
          Text(item.name)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          if item.isSelected {
            Image(systemName: "checkmark")
              .font(.system(size: 10, weight: .semibold))
          }
        }
        .frame(maxWidth: .infinity, minHeight: AppChromeStyle.workspaceSwitcherRowHeight)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Select \(item.name), \(serverAccessibilityTitle)")
      .pointingHandCursor()

      if !item.isDefault {
        Button(action: rename) {
          Image(systemName: "pencil")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rename \(item.name), \(serverAccessibilityTitle)")
        .pointingHandCursor()

        Button(action: delete) {
          Image(systemName: "trash")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(item.name), \(serverAccessibilityTitle)")
        .pointingHandCursor()
      }
    }
    .font(AppChromeStyle.labelFont(size: 12))
    .foregroundStyle(item.isSelected ? AppChromeStyle.selectedText : AppChromeStyle.primaryText)
    .padding(.horizontal, 4)
    .background(
      isHighlighted ? AppChromeStyle.selectedTabFill : Color.clear,
      in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
    )
    .padding(.horizontal, 4)
  }
}

private struct WorkspaceSwitcherMenu: View {
  let model: WorkspaceSwitcherModel
  let activate: (WorkspaceSwitcherAction) -> Void
  let rename: (WorkspaceSwitcherItem) -> Void
  let delete: (WorkspaceSwitcherItem) -> Void
  let dismiss: () -> Void
  @State private var highlightedEntry: WorkspaceSwitcherMenuEntry?
  @FocusState private var isFocused: Bool

  var body: some View {
    let entries = model.menuEntries
    let highlight = highlightedEntry.flatMap { entries.contains($0) ? $0 : nil } ?? entries.first

    VStack(spacing: 0) {
      ForEach(model.sections) { section in
        if model.showsSectionHeaders {
          sectionHeader(section, highlight: highlight)
        }
        ForEach(model.rows(in: section)) { item in
          let entry = WorkspaceSwitcherMenuEntry.workspace(item.id)
          WorkspaceSwitcherRow(
            item: item,
            isHighlighted: entry == highlight,
            serverAccessibilityTitle: section.accessibilityTitle,
            select: { activate(entry.action) },
            rename: { rename(item) },
            delete: { delete(item) }
          )
          .onHover { if $0 { highlightedEntry = entry } }
        }
      }

      Divider()

      footerButton(
        "Create Workspace", icon: "plus", entry: model.footerCreate,
        highlight: highlight, enabled: model.canCreateOnSelectedServer
      )
      .accessibilityLabel("Create Workspace, \(model.selectedSection.accessibilityTitle)")
      Divider()

      footerButton(
        "Add Server…", icon: ServerDeviceKind.server.symbolName,
        entry: .footerAction(.addServer), highlight: highlight
      )
    }
    .padding(.vertical, 6)
    .frame(width: AppChromeStyle.workspaceSwitcherPopoverWidth)
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onAppear {
      let selectedEntry = model.selectedItem.map { WorkspaceSwitcherMenuEntry.workspace($0.id) }
      highlightedEntry = selectedEntry.flatMap { entries.contains($0) ? $0 : nil }
      isFocused = true
    }
    .onKeyPress(keys: [.downArrow, .upArrow, .tab, KeyEquivalent("\u{19}")], phases: .down) {
      press in
      let backward =
        press.key == .upArrow || press.key == KeyEquivalent("\u{19}")
        || press.modifiers.contains(.shift)
      guard let highlight, let index = entries.firstIndex(of: highlight) else { return .ignored }
      let offset = backward ? entries.count - 1 : 1
      highlightedEntry = entries[(index + offset) % entries.count]
      return .handled
    }
    .onKeyPress(.return) {
      guard let highlight else { return .ignored }
      activate(highlight.action)
      return .handled
    }
    .onKeyPress(.escape) {
      dismiss()
      return .handled
    }
  }

  private func sectionHeader(
    _ section: WorkspaceSwitcherSection,
    highlight: WorkspaceSwitcherMenuEntry?
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Image(systemName: section.deviceKind.symbolName)
          .accessibilityHidden(true)
        if section.id != model.local.id {
          WorkspaceSwitcherStatusDot(status: section.status)
        }
        Text(section.name)
          .lineLimit(1)
          .accessibilityLabel(section.accessibilityTitle)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 4)

        if section.status == .connected, let entry = section.headerAction {
          headerButton(
            entry, highlight: highlight, label: "Create Workspace, \(section.accessibilityTitle)"
          ) {
            Image(systemName: "plus")
          }
        } else if let entry = section.headerAction {
          if section.status == .offline {
            Text("Offline ·")
              .accessibilityHidden(true)
          }
          headerButton(entry, highlight: highlight, label: "Retry, \(section.accessibilityTitle)") {
            Text("Retry")
          }
        } else {
          Text(section.status.label)
            .accessibilityHidden(true)
        }
      }

      if case .unavailable(let reason) = section.status {
        Text(reason)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityHidden(true)
      }
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
  }

  private func headerButton<Label: View>(
    _ entry: WorkspaceSwitcherMenuEntry,
    highlight: WorkspaceSwitcherMenuEntry?,
    label: String,
    @ViewBuilder content: () -> Label
  ) -> some View {
    Button {
      activate(entry.action)
    } label: {
      content()
        .padding(.horizontal, 5)
        .frame(minHeight: 20)
        .background(
          highlight == entry ? AppChromeStyle.selectedTabFill : Color.clear,
          in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .pointingHandCursor()
    .onHover { if $0 { highlightedEntry = entry } }
  }

  private func footerButton(
    _ title: String,
    icon: String,
    entry: WorkspaceSwitcherMenuEntry,
    highlight: WorkspaceSwitcherMenuEntry?,
    enabled: Bool = true
  ) -> some View {
    Button {
      activate(entry.action)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: icon)
          .frame(width: AppChromeStyle.toolbarIconSize, alignment: .leading)
          .accessibilityHidden(true)
        Text(title)
      }
      .padding(.horizontal, 10)
      .frame(
        maxWidth: .infinity, minHeight: AppChromeStyle.workspaceSwitcherRowHeight,
        alignment: .leading
      )
      .background(
        highlight == entry ? AppChromeStyle.selectedTabFill : Color.clear,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .pointingHandCursor()
    .onHover { if $0 && enabled { highlightedEntry = entry } }
  }
}

private struct WorkspaceSwitcherStatusDot: View {
  let status: WorkspaceSwitcherSection.Status

  var body: some View {
    Group {
      if status == .connected {
        Circle().fill(IbudoTheme.accent)
      } else {
        Circle().strokeBorder(AppChromeStyle.secondaryText)
      }
    }
    .frame(
      width: AppChromeStyle.workspaceSwitcherStatusDotSize,
      height: AppChromeStyle.workspaceSwitcherStatusDotSize
    )
    .accessibilityHidden(true)
  }
}
