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
  let renameIntent: WorkspaceRenameIntentState?
  let onMenuClosed: (() -> Void)?
  let isCommandPaletteOpen: Bool

  init(
    model: WorkspaceSwitcherModel,
    dispatchRemoteAction: (
      (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult
    )? = nil,
    renameIntent: WorkspaceRenameIntentState? = nil,
    onMenuClosed: (() -> Void)? = nil,
    isCommandPaletteOpen: Bool = false,
    dispatchAction: @escaping (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
    self.dispatchRemoteAction = dispatchRemoteAction
    self.renameIntent = renameIntent
    self.onMenuClosed = onMenuClosed
    self.isCommandPaletteOpen = isCommandPaletteOpen
  }

  var body: some View {
    Button {
      state.isPopoverPresented.toggle()
    } label: {
      HStack(spacing: AppChromeStyle.workspaceSwitcherItemSpacing) {
        if model.selectedItem != nil || model.selectedSection.id != model.local.id {
          WorkspaceSwitcherChip(index: model.selectedItem?.index, style: model.chipStyle)
        }
        let name = model.selectedItem?.name ?? "Workspace"
        Text(name)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(width: AppChromeStyle.statusBarTitleWidth(name), alignment: .leading)

        Image(systemName: "chevron.down")
          .font(IbudoTheme.iconFont(size: 8, weight: .semibold))
          .foregroundStyle(AppChromeStyle.tertiaryText)
      }
      .font(AppChromeStyle.labelFont(size: AppChromeStyle.workspaceTabTitleFontSize))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .padding(.horizontal, AppChromeStyle.workspaceSwitcherHorizontalPadding)
      .frame(height: AppChromeStyle.tabStripHeight)
      .fixedSize()
      .contentShape(Rectangle())
    }
    .accessibilityLabel(model.closedButtonAccessibilityTitle)
    .buttonStyle(.plain)
    .background(isHovered ? AppChromeStyle.selectedTabFill : Color.clear)
    .onHover { isHovered = $0 }
    .pointingHandCursor()
    .popover(isPresented: $state.isPopoverPresented, arrowEdge: .top) {
      WorkspaceSwitcherMenu(
        model: model,
        activate: activate,
        rename: beginRename,
        delete: { item in
          dispatchDelete(item.id, graphID: item.graphID, confirmation: .none)
        },
        dismiss: { state.isPopoverPresented = false }
      )
      .onDisappear { onMenuClosed?() }
    }
    // Otherwise the list outlives the palette and the keyboard has nowhere to go when it closes.
    .onChange(of: isCommandPaletteOpen) { _, open in
      if open { state.isPopoverPresented = false }
    }
    .onChange(of: renameIntent?.requested, initial: true) { _, requested in
      guard let requested else { return }
      renameIntent?.clear()
      if let item = model.items.first(where: { $0.id == requested && !$0.isDefault }) {
        beginRename(item)
      }
    }
    .sheet(item: $renameItem) { item in
      VStack(spacing: 12) {
        TextField("Workspace name", text: $renameText)
          .textFieldStyle(.roundedBorder)

        HStack {
          Spacer(minLength: 0)
          Button {
            state.cancelRename()
            renameItem = nil
          } label: {
            Text("Cancel").font(AppChromeStyle.bodyFont(size: 12))
          }
          .keyboardShortcut(.cancelAction)
          Button {
            submitRename(item)
          } label: {
            Text("Rename").font(AppChromeStyle.bodyFont(size: 12))
          }
          .keyboardShortcut(.defaultAction)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 12))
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
          Button {
            state.confirmation = nil
          } label: {
            Text("Cancel").font(AppChromeStyle.bodyFont(size: 12))
          }
          .keyboardShortcut(.cancelAction)
          Spacer(minLength: 0)
          Button {
            dispatchDelete(
              pending.workspace,
              graphID: pending.graphID,
              confirmation: .confirmed(pending.prompt.id)
            )
          } label: {
            Text("Delete").font(AppChromeStyle.bodyFont(size: 12))
          }
        }
      }
      .font(AppChromeStyle.bodyFont(size: 12))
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

  private func beginRename(_ item: WorkspaceSwitcherItem) {
    renameItem = item
    renameText = item.name
    state.beginRename(item)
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

/// A workspace's most urgent pane glyph, and how many of its panes need the user.
private struct WorkspaceAttentionMark: View {
  let summary: WorkspaceAttentionSummary

  var body: some View {
    HStack(spacing: 4) {
      if let top = summary.top {
        PaneStatusGlyph(indicator: top, size: 10)
          .accessibilityHidden(true)
      }
      if summary.needsYou > 0 {
        Text("\(summary.needsYou)")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(IbudoTheme.warning)
          .padding(.horizontal, 5)
          .background(IbudoTheme.warning.opacity(0.15), in: Capsule())
          .accessibilityHidden(true)
      }
    }
  }
}

private struct WorkspaceSwitcherRow: View {
  static let horizontalPadding: CGFloat = 4

  let item: WorkspaceSwitcherItem
  let isHighlighted: Bool
  let indexLeadingPadding: CGFloat
  let serverAccessibilityTitle: String
  let canEdit: Bool
  let select: () -> Void
  let rename: () -> Void
  let delete: () -> Void
  var store: PaneStatusStore = .shared

  var body: some View {
    let actionOpacity = isHighlighted ? 1.0 : 0.0
    let attention = store.summary(for: item.paneIDs)
    HStack(spacing: 6) {
      Button(action: select) {
        HStack(spacing: 8) {
          Text("\(item.index)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .frame(width: AppChromeStyle.workspaceSwitcherIndexWidth, alignment: .trailing)
          Text(item.name)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          WorkspaceAttentionMark(summary: attention)
          if item.isSelected {
            Image(systemName: "checkmark")
              .font(IbudoTheme.iconFont(size: 10, weight: .semibold))
          }
        }
        .padding(.leading, indexLeadingPadding)
        .frame(maxWidth: .infinity, minHeight: AppChromeStyle.workspaceSwitcherRowHeight)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        "Select \(item.name), \(serverAccessibilityTitle)"
          + (attention.needsYou > 0 ? ", \(attention.needsYou) need you" : "")
      )
      .pointingHandCursor()

      if canEdit {
        Button(action: rename) {
          Image(systemName: "pencil")
            .opacity(actionOpacity)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rename \(item.name), \(serverAccessibilityTitle)")
        .accessibilityHidden(false)
        .pointingHandCursor()

        Button(action: delete) {
          Image(systemName: "trash")
            .opacity(actionOpacity)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(item.name), \(serverAccessibilityTitle)")
        .accessibilityHidden(false)
        .pointingHandCursor()
      }
    }
    .font(AppChromeStyle.labelFont(size: 12))
    .foregroundStyle(item.isSelected ? AppChromeStyle.selectedText : AppChromeStyle.primaryText)
    .padding(.horizontal, Self.horizontalPadding)
    .background(
      isHighlighted ? AppChromeStyle.selectedTabFill : Color.clear,
      in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
    )
    .padding(.horizontal, Self.horizontalPadding)
  }
}

private struct WorkspaceSwitcherMenu: View {
  private static let headerHorizontalPadding: CGFloat = 10
  private static let headerItemSpacing: CGFloat = 4

  let model: WorkspaceSwitcherModel
  let activate: (WorkspaceSwitcherAction) -> Void
  let rename: (WorkspaceSwitcherItem) -> Void
  let delete: (WorkspaceSwitcherItem) -> Void
  let dismiss: () -> Void
  @State private var highlightedEntry: WorkspaceSwitcherMenuEntry?
  @State private var entryFrames: [WorkspaceSwitcherEntryFrame] = []
  @FocusState private var isFocused: Bool

  var body: some View {
    let entries = model.menuEntries
    let highlight = highlightedEntry.flatMap { entries.contains($0) ? $0 : nil }

    VStack(spacing: 0) {
      ForEach(model.sections) { section in
        let isRemote = section.id != model.local.id
        let showsHeader = model.showsSectionHeaders
        let nameInset = Self.rowInset
        if showsHeader {
          if isRemote {
            Divider().padding(.vertical, 4)
          }
          sectionHeader(section, isRemote: isRemote, nameInset: nameInset, highlight: highlight)
        }
        ForEach(model.rows(in: section)) { item in
          let entry = WorkspaceSwitcherMenuEntry.workspace(item.id)
          WorkspaceSwitcherRow(
            item: item,
            isHighlighted: entry == highlight,
            indexLeadingPadding: showsHeader
              ? nameInset - 2 * WorkspaceSwitcherRow.horizontalPadding : 0,
            serverAccessibilityTitle: section.accessibilityTitle,
            canEdit: !item.isDefault && section.status == .connected,
            select: { activate(entry.action) },
            rename: { rename(item) },
            delete: { delete(item) }
          )
          .workspaceSwitcherEntryFrame(entry)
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
    .coordinateSpace(.named(WorkspaceSwitcherEntryFrame.coordinateSpace))
    .onPreferenceChange(WorkspaceSwitcherEntryFrame.Key.self) { entryFrames = $0 }
    // AppKit tracking, not SwiftUI hover: in this popover `onHover` fired for rows up to 43pt from
    // the pointer, and `onContinuousHover` went silent over the buttons, so the highlight ran ahead.
    .background {
      PointerTrackingRegion { location in
        let hovered = location.flatMap { point in
          entryFrames.first { $0.frame.contains(point) }?.entry
        }
        if hovered != highlightedEntry { highlightedEntry = hovered }
      }
    }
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
      guard !entries.isEmpty else { return .ignored }
      let next: Int
      if let highlight, let index = entries.firstIndex(of: highlight) {
        next = (index + (backward ? entries.count - 1 : 1)) % entries.count
      } else {
        next = backward ? entries.count - 1 : 0
      }
      ChromeMotion.animate(.easeOut(duration: 0.12)) {
        highlightedEntry = entries[next]
      }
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

  // One inset for every machine keeps the workspace columns aligned across groups.
  @MainActor private static var rowInset: CGFloat {
    headerHorizontalPadding + AppChromeStyle.toolbarIconSlot + headerItemSpacing
  }

  private func sectionHeader(
    _ section: WorkspaceSwitcherSection,
    isRemote: Bool,
    nameInset: CGFloat,
    highlight: WorkspaceSwitcherMenuEntry?
  ) -> some View {
    let serverColor = isRemote && section.status == .connected ? section.color?.swiftUIColor : nil
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: Self.headerItemSpacing) {
        Image(systemName: section.deviceKind.symbolName)
          .foregroundStyle(serverColor ?? AppChromeStyle.secondaryText)
          .frame(width: AppChromeStyle.toolbarIconSlot)
          .accessibilityHidden(true)
        Text(section.name)
          .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
          .truncationMode(.tail)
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
          .padding(.leading, nameInset - Self.headerHorizontalPadding)
          .accessibilityHidden(true)
      }
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, Self.headerHorizontalPadding)
    .padding(.vertical, 4)
    .padding(.top, 2)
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
    .workspaceSwitcherEntryFrame(entry)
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
          .frame(width: AppChromeStyle.toolbarIconSlot, alignment: .leading)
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
    .workspaceSwitcherEntryFrame(entry)
  }
}

/// Where each highlightable entry sits, so the pointer tracker can map a location to an entry.
private struct WorkspaceSwitcherEntryFrame: Equatable, Sendable {
  static let coordinateSpace = "WorkspaceSwitcherMenu"

  let entry: WorkspaceSwitcherMenuEntry
  let frame: CGRect

  struct Key: PreferenceKey {
    static let defaultValue: [WorkspaceSwitcherEntryFrame] = []
    static func reduce(
      value: inout [WorkspaceSwitcherEntryFrame], nextValue: () -> [WorkspaceSwitcherEntryFrame]
    ) {
      value.append(contentsOf: nextValue())
    }
  }
}

extension View {
  fileprivate func workspaceSwitcherEntryFrame(_ entry: WorkspaceSwitcherMenuEntry) -> some View {
    background {
      GeometryReader { geometry in
        Color.clear.preference(
          key: WorkspaceSwitcherEntryFrame.Key.self,
          value: [
            WorkspaceSwitcherEntryFrame(
              entry: entry,
              frame: geometry.frame(in: .named(WorkspaceSwitcherEntryFrame.coordinateSpace))
            )
          ]
        )
      }
    }
  }
}

/// Reports the pointer in this view's top-left coordinates, or `nil` once it leaves.
private struct PointerTrackingRegion: NSViewRepresentable {
  let pointerMoved: (CGPoint?) -> Void

  func makeNSView(context: Context) -> PointerTrackingNSView {
    let view = PointerTrackingNSView()
    view.pointerMoved = pointerMoved
    return view
  }

  func updateNSView(_ view: PointerTrackingNSView, context: Context) {
    view.pointerMoved = pointerMoved
  }
}

private final class PointerTrackingNSView: NSView {
  var pointerMoved: (CGPoint?) -> Void = { _ in }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(false)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
        owner: self
      ))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }

  override func mouseEntered(with event: NSEvent) {
    report(event)
  }

  override func mouseMoved(with event: NSEvent) {
    report(event)
  }

  override func mouseExited(with event: NSEvent) {
    pointerMoved(nil)
  }

  private func report(_ event: NSEvent) {
    pointerMoved(convert(event.locationInWindow, from: nil))
  }
}
