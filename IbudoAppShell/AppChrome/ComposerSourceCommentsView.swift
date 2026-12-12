import AppKit
import IbudoCore
import SwiftUI

struct ComposerSourceCommentSummaryRow: Equatable, Identifiable {
  let id: ComposerSourceCommentID
  let displayPath: String
  let rangeLabel: String
  let commentText: String
  var canOpen = true

  var accessibilityLabel: String {
    "\(displayPath), \(rangeLabel)"
  }
}

@MainActor
final class ComposerSourceCommentsInteraction: ObservableObject {
  static let dismissalDelayNanoseconds: UInt64 = 180_000_000

  @Published var isSummaryPresented = false
  private var dismissalTask: Task<Void, Never>?

  func openSummary() {
    cancelDismissal()
    isSummaryPresented = true
  }

  func pointerEntered() {
    openSummary()
  }

  func pointerExited() {
    dismissalTask?.cancel()
    dismissalTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: Self.dismissalDelayNanoseconds)
      guard !Task.isCancelled else { return }
      self?.isSummaryPresented = false
    }
  }

  func cancelDismissal() {
    dismissalTask?.cancel()
    dismissalTask = nil
  }

  func resetSummary() {
    cancelDismissal()
    if isSummaryPresented {
      isSummaryPresented = false
    }
  }
}

struct ComposerSourceCommentsView: View {
  static let summaryMaximumHeight: CGFloat = 260
  static let summaryWidth: CGFloat = 360
  static let pillAccessibilityIdentifier = "composer-source-comments-pill"
  static let scrollAccessibilityIdentifier = "composer-source-comments-scroll"
  static let removeAllAccessibilityIdentifier = "composer-source-comments-remove-all"
  static let pillHoverIdentifier = "composer-source-comments-pill-hover"
  static let summaryHoverIdentifier = "composer-source-comments-summary-hover"

  let workspaceTabID: WorkspaceTabID
  let rows: [ComposerSourceCommentSummaryRow]
  let remove: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  let open: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  let removeAll: (WorkspaceTabID) -> Void
  @StateObject private var interaction: ComposerSourceCommentsInteraction

  init(
    workspaceTabID: WorkspaceTabID,
    rows: [ComposerSourceCommentSummaryRow],
    remove: @escaping (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in },
    open: @escaping (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in },
    removeAll: @escaping (WorkspaceTabID) -> Void,
    interaction: ComposerSourceCommentsInteraction = ComposerSourceCommentsInteraction()
  ) {
    self.workspaceTabID = workspaceTabID
    self.rows = rows
    self.remove = remove
    self.open = open
    self.removeAll = removeAll
    _interaction = StateObject(wrappedValue: interaction)
  }

  var body: some View {
    Group {
      if !rows.isEmpty {
        ComposerSourceCommentsButton(
          title: commentCountLabel,
          accessibilityIdentifier: Self.pillAccessibilityIdentifier,
          accessibilityHelp: "Shows source comment summary",
          imageSystemName: "text.bubble",
          action: interaction.openSummary
        )
        .background(
          ComposerSourceCommentsHoverRegion(
            identifier: Self.pillHoverIdentifier,
            pointerEntered: interaction.pointerEntered,
            pointerExited: interaction.pointerExited
          )
        )
        .fixedSize()
        .frame(height: AppChromeStyle.smallControlHeight)
        .popover(isPresented: $interaction.isSummaryPresented, arrowEdge: .bottom) {
          summary
        }
        .onDisappear(perform: interaction.cancelDismissal)
        .transition(ChromeMotion.pop)
      }
    }
    .onChange(of: rows.isEmpty) { _, isEmpty in
      if isEmpty {
        Task { interaction.resetSummary() }
      }
    }
    .onChange(of: workspaceTabID) { _, _ in
      Task { interaction.resetSummary() }
    }
  }

  var commentCountLabel: String {
    rows.count == 1 ? "1 comment" : "\(rows.count) comments"
  }

  /// A row plus its divider; the text inside grows with the interface font size.
  @MainActor private var rowHeight: CGFloat { 59 * FontState.shared.fonts.uiScale }

  private var summary: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(rows) { row in
            ComposerSourceCommentSummaryRowView(
              row: row,
              open: {
                interaction.resetSummary()
                open(workspaceTabID, row.id)
              },
              remove: { remove(workspaceTabID, row.id) }
            )
            .frame(maxWidth: .infinity, minHeight: rowHeight - 1)
            if row.id != rows.last?.id {
              Divider()
            }
          }
        }
      }
      .frame(height: min(CGFloat(rows.count) * rowHeight, Self.summaryMaximumHeight - 13))
      .clipped()
      .accessibilityIdentifier(Self.scrollAccessibilityIdentifier)

      Divider()

      ComposerSourceCommentsButton(
        title: "Remove All Comments",
        accessibilityIdentifier: Self.removeAllAccessibilityIdentifier,
        accessibilityHelp: "Immediately removes every source comment from this draft",
        isDestructive: true,
        action: {
          removeAllComments()
        }
      )
      .fixedSize()
      .padding(10)
    }
    .frame(width: Self.summaryWidth)
    .background(
      ComposerSourceCommentsHoverRegion(
        identifier: Self.summaryHoverIdentifier,
        pointerEntered: interaction.pointerEntered,
        pointerExited: interaction.pointerExited
      ))
  }

  func removeAllComments() {
    removeAll(workspaceTabID)
  }

}

struct ComposerSourceCommentSummaryRowView: NSViewRepresentable {
  let row: ComposerSourceCommentSummaryRow
  var open: () -> Void = {}
  var remove: () -> Void = {}

  func makeNSView(context: Context) -> ComposerSourceCommentSummaryNSView {
    ComposerSourceCommentSummaryNSView()
  }

  func updateNSView(_ view: ComposerSourceCommentSummaryNSView, context: Context) {
    view.update(row)
    view.open = row.canOpen ? open : {}
    view.remove = remove
  }
}

final class ComposerSourceCommentSummaryNSView: NSView {
  var open: () -> Void = {}
  var remove: () -> Void = {}
  let deleteButton = ComposerSourceCommentsNSButton(title: "", target: nil, action: nil)

  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit === deleteButton || hit.isDescendant(of: deleteButton) ? hit : self
  }

  override func mouseUp(with event: NSEvent) { open() }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 49 { open() } else { super.keyDown(with: event) }
  }

  override func accessibilityPerformPress() -> Bool {
    open()
    return true
  }

  @objc private func deleteComment() { remove() }

  let pathField = ThemeTextField(labelWithString: "")
  let rangeField = ThemeTextField(labelWithString: "")
  let commentField = ThemeTextField(wrappingLabelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityHelp("Open comment file")

    pathField.tokenFont = { IbudoTheme.uiFont(size: 11, weight: .medium) }
    pathField.role = .primary
    pathField.lineBreakMode = .byTruncatingMiddle
    pathField.maximumNumberOfLines = 1
    pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    rangeField.tokenFont = { IbudoTheme.uiFont(size: 11, weight: .medium) }
    rangeField.role = .tertiary
    rangeField.setContentCompressionResistancePriority(.required, for: .horizontal)
    commentField.tokenFont = { IbudoTheme.uiFont(size: 11) }
    commentField.role = .secondary
    commentField.lineBreakMode = .byTruncatingTail
    commentField.maximumNumberOfLines = 2

    deleteButton.target = self
    deleteButton.action = #selector(deleteComment)
    deleteButton.bezelStyle = .roundRect
    deleteButton.isBordered = false
    deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
    deleteButton.role = .secondary
    deleteButton.setAccessibilityHelp("Remove this comment from the draft")
    deleteButton.translatesAutoresizingMaskIntoConstraints = false
    addSubview(deleteButton)
    setAccessibilityChildren([deleteButton])
    let heading = NSStackView(views: [pathField, rangeField])
    heading.orientation = .horizontal
    heading.spacing = 6
    let content = NSStackView(views: [heading, commentField])
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = 4
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      content.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -8),
      deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      deleteButton.widthAnchor.constraint(equalToConstant: 24),
      content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      heading.widthAnchor.constraint(equalTo: content.widthAnchor),
      commentField.widthAnchor.constraint(equalTo: content.widthAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  func update(_ row: ComposerSourceCommentSummaryRow) {
    deleteButton.setAccessibilityIdentifier("composer-source-comment-delete-\(row.id.rawValue)")
    deleteButton.setAccessibilityLabel("Delete comment, \(row.accessibilityLabel)")
    setAccessibilityIdentifier("composer-source-comment-open-\(row.id.rawValue)")
    setAccessibilityRole(row.canOpen ? .button : .group)
    setAccessibilityHelp(row.canOpen ? "Open comment file" : "Captured diff comment")
    pathField.stringValue = row.displayPath
    rangeField.stringValue = row.rangeLabel
    commentField.stringValue = row.commentText
    setAccessibilityLabel(row.accessibilityLabel)
    setAccessibilityValue(row.commentText)
  }
}

struct ComposerSourceCommentsButton: NSViewRepresentable {
  let title: String
  let accessibilityIdentifier: String
  let accessibilityHelp: String
  var imageSystemName: String?
  var isDestructive = false
  let action: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(action: action)
  }

  func makeNSView(context: Context) -> ComposerSourceCommentsNSButton {
    let button = ComposerSourceCommentsNSButton(
      title: title,
      target: context.coordinator,
      action: #selector(Coordinator.activate)
    )
    button.bezelStyle = .roundRect
    button.controlSize = .small
    button.tokenFont = { IbudoTheme.uiFont(size: 11, weight: .medium) }
    button.imagePosition = .imageLeading
    button.image = imageSystemName.flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)
    }
    button.setAccessibilityIdentifier(accessibilityIdentifier)
    button.setAccessibilityLabel(title)
    button.setAccessibilityHelp(accessibilityHelp)
    button.role = isDestructive ? .error : .primary
    return button
  }

  func updateNSView(_ button: ComposerSourceCommentsNSButton, context: Context) {
    context.coordinator.action = action
    button.title = title
    button.setAccessibilityLabel(title)
    button.image = imageSystemName.flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)
    }
    button.role = isDestructive ? .error : .primary
  }

  final class Coordinator: NSObject {
    var action: () -> Void

    init(action: @escaping () -> Void) {
      self.action = action
    }

    @objc func activate() {
      action()
    }
  }
}

final class ComposerSourceCommentsNSButton: ThemeTintedButton {
  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 49 {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }

  override func accessibilityPerformPress() -> Bool {
    guard let action else { return false }
    return NSApp.sendAction(action, to: target, from: self)
  }
}

struct ComposerSourceCommentsHoverRegion: NSViewRepresentable {
  let identifier: String
  let pointerEntered: () -> Void
  let pointerExited: () -> Void

  func makeNSView(context: Context) -> ComposerSourceCommentsHoverNSView {
    let view = ComposerSourceCommentsHoverNSView()
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
    view.pointerEntered = pointerEntered
    view.pointerExited = pointerExited
    return view
  }

  func updateNSView(_ view: ComposerSourceCommentsHoverNSView, context: Context) {
    view.pointerEntered = pointerEntered
    view.pointerExited = pointerExited
  }
}

final class ComposerSourceCommentsHoverNSView: NSView {
  var pointerEntered: () -> Void = {}
  var pointerExited: () -> Void = {}

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(false)
    // `.inVisibleRect` keeps the area synced with `visibleRect`, so install it once
    // instead of waiting for `updateTrackingAreas()`, which AppKit may defer.
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
        owner: self
      ))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }

  override func mouseEntered(with event: NSEvent) {
    pointerEntered()
  }

  override func mouseExited(with event: NSEvent) {
    pointerExited()
  }
}
