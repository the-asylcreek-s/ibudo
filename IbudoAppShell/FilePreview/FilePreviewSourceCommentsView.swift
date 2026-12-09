import AppKit
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

public enum FilePreviewSourceCommentMutationResult: Equatable, Sendable {
  case updated
  case invalidComment
  case stalePreview
  case commentNotFound
  case failed
}

public struct FilePreviewSourceCommentAddRequest: Sendable {
  public init(workspaceTabID: WorkspaceTabID, paneContentID: PaneContentID,
    location: LocalFileLocation, lineRange: ComposerSourceLineRange, selectedText: String, commentText: String) {
    self.init(workspaceTabID: workspaceTabID, paneContentID: paneContentID,
      location: .local(location), lineRange: lineRange, selectedText: selectedText, commentText: commentText)
  }

  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: FilePreviewLocation
  public let remoteTarget: TerminalContextTarget?
  public let previewRequestID: String?
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let commentText: String

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: FilePreviewLocation,
    remoteTarget: TerminalContextTarget? = nil,
    previewRequestID: String? = nil,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    commentText: String
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.remoteTarget = remoteTarget
    self.previewRequestID = previewRequestID
    self.lineRange = lineRange
    self.selectedText = selectedText
    self.commentText = commentText
  }
}

public struct FilePreviewSourceCommentEditRequest: Sendable {
  public init(workspaceTabID: WorkspaceTabID, paneContentID: PaneContentID,
    location: LocalFileLocation, commentID: ComposerSourceCommentID, commentText: String) {
    self.init(workspaceTabID: workspaceTabID, paneContentID: paneContentID,
      location: .local(location), commentID: commentID, commentText: commentText)
  }

  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: FilePreviewLocation
  public let remoteTarget: TerminalContextTarget?
  public let previewRequestID: String?
  public let commentID: ComposerSourceCommentID
  public let commentText: String

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: FilePreviewLocation,
    remoteTarget: TerminalContextTarget? = nil,
    previewRequestID: String? = nil,
    commentID: ComposerSourceCommentID,
    commentText: String
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.remoteTarget = remoteTarget
    self.previewRequestID = previewRequestID
    self.commentID = commentID
    self.commentText = commentText
  }
}

public struct FilePreviewSourceCommentDeleteRequest: Sendable {
  public init(workspaceTabID: WorkspaceTabID, paneContentID: PaneContentID,
    location: LocalFileLocation, commentID: ComposerSourceCommentID) {
    self.init(workspaceTabID: workspaceTabID, paneContentID: paneContentID,
      location: .local(location), commentID: commentID)
  }

  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: FilePreviewLocation
  public let remoteTarget: TerminalContextTarget?
  public let previewRequestID: String?
  public let commentID: ComposerSourceCommentID

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: FilePreviewLocation,
    remoteTarget: TerminalContextTarget? = nil,
    previewRequestID: String? = nil,
    commentID: ComposerSourceCommentID
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.remoteTarget = remoteTarget
    self.previewRequestID = previewRequestID
    self.commentID = commentID
  }
}

@MainActor
public struct FilePreviewSourceCommentActions {
  public let add: @MainActor (FilePreviewSourceCommentAddRequest) async -> FilePreviewSourceCommentMutationResult
  public let update: @MainActor (FilePreviewSourceCommentEditRequest) async -> FilePreviewSourceCommentMutationResult
  public let delete: @MainActor (FilePreviewSourceCommentDeleteRequest) async -> FilePreviewSourceCommentMutationResult
  public let canAdd: Bool
  public let canEdit: Bool

  public init(
    add: @escaping @MainActor (FilePreviewSourceCommentAddRequest) async -> FilePreviewSourceCommentMutationResult,
    update: @escaping @MainActor (FilePreviewSourceCommentEditRequest) async -> FilePreviewSourceCommentMutationResult = { _ in .stalePreview },
    delete: @escaping @MainActor (FilePreviewSourceCommentDeleteRequest) async -> FilePreviewSourceCommentMutationResult,
    canAdd: Bool = true,
    canEdit: Bool = true
  ) {
    self.add = add
    self.update = update
    self.delete = delete
    self.canAdd = canAdd
    self.canEdit = canEdit
  }

  public static let unavailable = FilePreviewSourceCommentActions(
    add: { _ in .stalePreview }, delete: { _ in .stalePreview }, canAdd: false, canEdit: false)
}

public struct FilePreviewSourceCommentEntry: Equatable {
  public let lineRange: ComposerSourceLineRange
  public let anchorY: CGFloat
  public let selectedText: String

  public init(
    lineRange: ComposerSourceLineRange,
    anchorY: CGFloat,
    selectedText: String
  ) {
    self.lineRange = lineRange
    self.anchorY = anchorY
    self.selectedText = selectedText
  }

  public var selectedTextWasTruncated: Bool {
    selectedText.utf8.count > ComposerSourceComment.selectedTextUTF8ByteLimit
  }
}

public enum FilePreviewSourceCommentsPresentation: Equatable {
  case entry(location: FilePreviewLocation, entry: FilePreviewSourceCommentEntry)
  case management(location: FilePreviewLocation, logicalLine: Int)

  public static func entry(location: LocalFileLocation, entry: FilePreviewSourceCommentEntry) -> Self {
    .entry(location: .local(location), entry: entry)
  }

  public static func management(location: LocalFileLocation, logicalLine: Int) -> Self {
    .management(location: .local(location), logicalLine: logicalLine)
  }

  var location: FilePreviewLocation {
    switch self {
    case .entry(let location, _), .management(let location, _):
      location
    }
  }
}

@MainActor
public struct FilePreviewSourceCommentsView: View {
  let workspaceTabID: WorkspaceTabID
  let paneContentID: PaneContentID
  let presentation: FilePreviewSourceCommentsPresentation
  let remoteTarget: TerminalContextTarget?
  let previewRequestID: String?
  let comments: [ComposerSourceComment]
  let actions: FilePreviewSourceCommentActions
  let close: (Bool) -> Void
  @State private var text: String
  @State private var selectedID: ComposerSourceCommentID?
  @State private var validationMessage: String?
  @State private var editorFocusNonce: UInt64 = 1
  @State private var hasMarkedText = false
  @State private var mutation: Task<Void, Never>?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    presentation: FilePreviewSourceCommentsPresentation,
    remoteTarget: TerminalContextTarget? = nil,
    previewRequestID: String? = nil,
    comments: [ComposerSourceComment],
    actions: FilePreviewSourceCommentActions,
    close: @escaping (Bool) -> Void
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.presentation = presentation
    self.remoteTarget = remoteTarget
    self.previewRequestID = previewRequestID
    self.comments = comments
    self.actions = actions
    self.close = close
    if case .management = presentation {
      _selectedID = State(initialValue: comments.first?.id)
      _text = State(initialValue: comments.first?.commentText ?? "")
    } else {
      _selectedID = State(initialValue: nil)
      _text = State(initialValue: "")
    }
  }

  private var selectedIndex: Int? {
    comments.firstIndex { $0.id == selectedID }
  }

  private var selectedComment: ComposerSourceComment? {
    selectedIndex.map { comments[$0] }
  }

  private var canNavigate: Bool {
    !hasMarkedText && text == selectedComment?.commentText
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if selectedID != nil, comments.count > 1 {
        ScrollView {
          VStack(spacing: 2) {
            ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
              FilePreviewSourceCommentButton(
                title:
                  "\(selectedID == comment.id ? "✓" : "  ")  \(comment.lineRange.label)  \(comment.commentText.replacingOccurrences(of: "\n", with: " "))",
                accessibilityIdentifier: "file-preview-source-comment-select-\(index)",
                accessibilityLabel:
                  "Comment \(index + 1) of \(comments.count), \(comment.lineRange.label), \(comment.commentText)",
                accessibilityValue: selectedID == comment.id ? "Selected" : nil,
                isSelectionRow: true,
                nextFocusAccessibilityIdentifier: index + 1 < comments.count
                  ? "file-preview-source-comment-select-\(index + 1)" : nil
              ) { selectComment(at: index) }
              .disabled(!canNavigate)
              .background(
                selectedID == comment.id ? IbudoTheme.accent.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 4)
              )
            }
          }
        }
        .frame(height: CGFloat(min(comments.count, 4)) * 28 - 2)
      }
      Text(lineRangeLabel)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.secondaryText)
      if case .entry(_, let entry) = presentation, entry.selectedTextWasTruncated {
        FilePreviewSourceCommentNotice(
          message: "Selected source truncated to 65,536 UTF-8 bytes",
          accessibilityIdentifier: "file-preview-source-comment-truncation-warning"
        )
        .fixedSize(horizontal: false, vertical: true)
      }
      if selectedID == nil || actions.canEdit {
        FilePreviewSourceCommentEditor(
          text: $text,
          hasMarkedText: $hasMarkedText,
          accessibilityIdentifier: selectedIndex.map {
            "file-preview-source-comment-edit-editor-\($0)"
          }
            ?? "file-preview-source-comment-entry-editor",
          focusRequestNonce: editorFocusNonce,
          onCommit: commit,
          onEscape: { close(true) }
        )
        .frame(height: 88)
      } else if let selectedComment {
        Text(selectedComment.commentText).textSelection(.enabled)
      }
      if let validationMessage {
        FilePreviewSourceCommentFeedback(message: validationMessage)
          .fixedSize(horizontal: false, vertical: true)
      }
      if comments.count > 1 && !canNavigate {
        Text("Save or cancel before switching comments.")
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText)
      }
      HStack(spacing: 8) {
        if let selectedComment, let selectedIndex {
          FilePreviewSourceCommentButton(
            title: "Delete",
            accessibilityIdentifier: "file-preview-source-comment-delete-\(selectedIndex)",
            accessibilityLabel: "Delete \(spokenValue)",
            accessibilityValue: spokenValue,
            isDestructive: true
          ) { delete(selectedComment) }
        }
        Spacer()
        FilePreviewSourceCommentButton(
          title: "Cancel",
          accessibilityIdentifier: selectedIndex.map {
            "file-preview-source-comment-edit-cancel-\($0)"
          }
            ?? "file-preview-source-comment-cancel",
          nextFocusAccessibilityIdentifier: selectedID == nil ? "file-preview-source-comment-add"
            : actions.canEdit ? selectedIndex.map { "file-preview-source-comment-save-\($0)" } : nil
        ) { close(true) }
        if selectedID == nil || actions.canEdit {
          FilePreviewSourceCommentButton(
            title: selectedID == nil ? "Add" : "Save",
            accessibilityIdentifier: selectedIndex.map { "file-preview-source-comment-save-\($0)" }
              ?? "file-preview-source-comment-add",
            accessibilityLabel: selectedID == nil ? "Add comment" : "Save \(spokenValue)"
          ) { commit(hasMarkedText: hasMarkedText) }
        }
      }
    }
    .disabled(mutation != nil)
    .onDisappear { mutation?.cancel() }
    .padding(12)
    .fixedSize(horizontal: false, vertical: true)
    .background(FilePreviewSourceCommentPanelAccessibilityView())
    .background {
      if let selectedIndex {
        FilePreviewSourceCommentRowAccessibilityView(
          index: selectedIndex, label: spokenValue, value: spokenValue)
      }
    }
    .onExitCommand { close(true) }
    .onChange(of: comments.map(\.id)) { _, ids in
      if let selectedID, !ids.contains(selectedID) { close(false) }
    }
  }

  private var lineRangeLabel: String {
    if case .entry(_, let entry) = presentation { return entry.lineRange.label }
    return selectedComment?.lineRange.label ?? ""
  }

  private var spokenValue: String {
    guard let selectedComment, let selectedIndex else { return "" }
    return
      "Comment \(selectedIndex + 1) of \(comments.count), \(presentation.location.path), \(selectedComment.lineRange.label), \(selectedComment.commentText)"
  }

  private func selectComment(at index: Int) {
    guard canNavigate, comments.indices.contains(index) else { return }
    selectedID = comments[index].id
    text = comments[index].commentText
    validationMessage = nil
    editorFocusNonce &+= 1
  }

  private func commit(hasMarkedText: Bool) {
    guard !hasMarkedText, mutation == nil else { return }
    let commentText = text
    guard !commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      validationMessage = "Enter a comment."
      return
    }
    switch presentation {
    case .entry(let location, let entry):
      perform {
        await actions.add(
          FilePreviewSourceCommentAddRequest(
            workspaceTabID: workspaceTabID,
            paneContentID: paneContentID,
            location: location,
            remoteTarget: remoteTarget,
            previewRequestID: previewRequestID,
            lineRange: entry.lineRange,
            selectedText: entry.selectedText,
            commentText: commentText
          ))
      }
    case .management:
      guard actions.canEdit, let selectedID else { return }
      perform {
        await actions.update(
          FilePreviewSourceCommentEditRequest(
            workspaceTabID: workspaceTabID,
            paneContentID: paneContentID,
            location: presentation.location,
            remoteTarget: remoteTarget,
            previewRequestID: previewRequestID,
            commentID: selectedID,
            commentText: commentText
          ))
      }
    }
  }

  private func delete(_ comment: ComposerSourceComment) {
    perform {
      await actions.delete(
        FilePreviewSourceCommentDeleteRequest(
          workspaceTabID: workspaceTabID,
          paneContentID: paneContentID,
          location: presentation.location,
            remoteTarget: remoteTarget,
            previewRequestID: previewRequestID,
          commentID: comment.id
        ))
    }
  }

  private func perform(_ operation: @escaping @MainActor () async -> FilePreviewSourceCommentMutationResult) {
    guard mutation == nil else { return }
    mutation = Task {
      let result = await operation()
      guard !Task.isCancelled else { return }
      mutation = nil
      handle(result)
    }
  }

  private func handle(_ result: FilePreviewSourceCommentMutationResult) {
    switch result {
    case .updated:
      validationMessage = nil
      close(true)
    case .invalidComment:
      validationMessage = "Enter a valid comment."
    case .stalePreview:
      validationMessage = "This source preview is no longer current."
    case .failed:
      validationMessage = "The comment could not be saved on the owning server."
    case .commentNotFound:
      validationMessage = "This comment is no longer available."
    }
  }
}

private struct FilePreviewSourceCommentEditor: NSViewRepresentable {
  @Binding var text: String
  @Binding var hasMarkedText: Bool
  let accessibilityIdentifier: String
  let focusRequestNonce: UInt64
  let onCommit: (Bool) -> Void
  let onEscape: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text, hasMarkedText: $hasMarkedText)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.borderType = .bezelBorder
    let textView = FilePreviewSourceCommentTextView()
    textView.isRichText = false
    textView.refreshTheme()
    textView.allowsUndo = true
    textView.delegate = context.coordinator
    textView.onCommit = onCommit
    textView.onEscape = onEscape
    textView.onMarkedTextChange = context.coordinator.updateMarkedText
    textView.setAccessibilityIdentifier(accessibilityIdentifier)
    scrollView.setAccessibilityIdentifier(accessibilityIdentifier + "-scroll")
    scrollView.documentView = textView
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? FilePreviewSourceCommentTextView else {
      return
    }
    textView.setAccessibilityIdentifier(accessibilityIdentifier)
    scrollView.setAccessibilityIdentifier(accessibilityIdentifier + "-scroll")
    context.coordinator.apply(text, to: textView)
    textView.onCommit = onCommit
    textView.onEscape = onEscape
    textView.onMarkedTextChange = context.coordinator.updateMarkedText
    textView.requestFocus(focusRequestNonce)
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    private var text: Binding<String>
    private var hasMarkedText: Binding<Bool>
    private var isApplyingText = false

    init(text: Binding<String>, hasMarkedText: Binding<Bool>) {
      self.text = text
      self.hasMarkedText = hasMarkedText
    }

    func textDidChange(_ notification: Notification) {
      guard !isApplyingText, let textView = notification.object as? NSTextView else { return }
      text.wrappedValue = textView.string
      updateMarkedText(textView.hasMarkedText())
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard !isApplyingText, let textView = notification.object as? NSTextView else { return }
      updateMarkedText(textView.hasMarkedText())
    }

    func apply(_ text: String, to textView: FilePreviewSourceCommentTextView) {
      guard textView.string != text else { return }
      isApplyingText = true
      textView.reportsMarkedTextChanges = false
      textView.string = text
      textView.reportsMarkedTextChanges = true
      isApplyingText = false
    }

    func updateMarkedText(_ value: Bool) {
      if hasMarkedText.wrappedValue != value {
        hasMarkedText.wrappedValue = value
      }
    }
  }
}

private struct FilePreviewSourceCommentButton: NSViewRepresentable {
  let title: String
  let accessibilityIdentifier: String
  var accessibilityLabel: String? = nil
  var accessibilityValue: String? = nil
  var isDestructive = false
  var isSelectionRow = false
  var focusRequestNonce: UInt64 = 0
  var nextFocusAccessibilityIdentifier: String?
  let action: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(action: action)
  }

  func makeNSView(context: Context) -> FilePreviewSourceCommentFocusableButton {
    let button = FilePreviewSourceCommentFocusableButton(
      title: title, target: context.coordinator, action: #selector(Coordinator.go))
    button.bezelStyle = .rounded
    let size: CGFloat = isSelectionRow ? 11 : 12
    button.tokenFont = { IbudoTheme.uiFont(size: size) }
    if isSelectionRow {
      button.isBordered = false
      button.alignment = .left
      button.lineBreakMode = .byTruncatingTail
    }
    button.setAccessibilityIdentifier(accessibilityIdentifier)
    button.setAccessibilityLabel(accessibilityLabel ?? title)
    button.setAccessibilityValue(accessibilityValue)
    if isDestructive {
      button.role = .error
    }
    return button
  }

  func updateNSView(_ button: FilePreviewSourceCommentFocusableButton, context: Context) {
    button.title = title
    button.setAccessibilityIdentifier(accessibilityIdentifier)
    button.isEnabled = context.environment.isEnabled
    button.setAccessibilityLabel(accessibilityLabel ?? title)
    button.setAccessibilityValue(accessibilityValue)
    context.coordinator.action = action
    button.nextFocusAccessibilityIdentifier = nextFocusAccessibilityIdentifier
    button.requestFocus(focusRequestNonce)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: FilePreviewSourceCommentFocusableButton,
    context: Context
  ) -> CGSize? {
    if isSelectionRow {
      return CGSize(width: proposal.width ?? 336, height: 26)
    }
    return nsView.intrinsicContentSize
  }

  final class Coordinator: NSObject {
    var action: () -> Void

    init(action: @escaping () -> Void) {
      self.action = action
    }

    @objc func go() {
      action()
    }
  }
}

private struct FilePreviewSourceCommentPanelAccessibilityView: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.setAccessibilityIdentifier("file-preview-source-comments-panel")
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

private struct FilePreviewSourceCommentRowAccessibilityView: NSViewRepresentable {
  let index: Int
  let label: String
  let value: String

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.group)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    view.setAccessibilityIdentifier("file-preview-source-comment-row-\(index)")
    view.setAccessibilityLabel(label)
    view.setAccessibilityValue(value)
  }
}

private final class FilePreviewSourceCommentFocusableButton: ThemeTintedButton {
  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

  private var requestedFocusNonce: UInt64 = 0
  private var fulfilledFocusNonce: UInt64 = 0
  var nextFocusAccessibilityIdentifier: String?

  func requestFocus(_ nonce: UInt64) {
    requestedFocusNonce = nonce
    acquireFocusIfNeeded()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    acquireFocusIfNeeded()
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 49 {
      performClick(nil)
      return
    }
    if event.keyCode == 48 {
      if event.modifierFlags.contains(.shift) {
        window?.selectPreviousKeyView(self)
        return
      }
      if let nextFocusAccessibilityIdentifier,
        let contentView = window?.contentView,
        let target = descendantButton(
          identifier: nextFocusAccessibilityIdentifier,
          in: contentView
        )
      {
        window?.makeFirstResponder(target)
        return
      }
      window?.selectNextKeyView(self)
      return
    }
    super.keyDown(with: event)
  }

  override func accessibilityPerformPress() -> Bool {
    performClick(nil)
    return true
  }

  private func acquireFocusIfNeeded() {
    guard requestedFocusNonce != 0,
      requestedFocusNonce != fulfilledFocusNonce,
      let window
    else { return }
    if window.makeFirstResponder(self) {
      fulfilledFocusNonce = requestedFocusNonce
    }
  }

  private func descendantButton(identifier: String, in view: NSView) -> NSButton? {
    if let button = view as? NSButton,
      button.accessibilityIdentifier() == identifier
    {
      return button
    }
    return view.subviews.lazy.compactMap {
      self.descendantButton(identifier: identifier, in: $0)
    }.first
  }
}

private struct FilePreviewSourceCommentFeedback: NSViewRepresentable {
  let message: String

  func makeNSView(context: Context) -> NSTextField {
    let field = ThemeTextField(labelWithString: message)
    field.role = .error
    field.tokenFont = { IbudoTheme.uiFont(size: 11) }
    field.maximumNumberOfLines = 2
    field.setAccessibilityIdentifier("file-preview-source-comment-validation")
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    field.stringValue = message
  }
}

private struct FilePreviewSourceCommentNotice: NSViewRepresentable {
  let message: String
  let accessibilityIdentifier: String

  func makeNSView(context: Context) -> NSTextField {
    let field = ThemeTextField(labelWithString: message)
    field.role = .secondary
    field.tokenFont = { IbudoTheme.uiFont(size: 11) }
    field.maximumNumberOfLines = 2
    field.setAccessibilityIdentifier(accessibilityIdentifier)
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    field.stringValue = message
  }
}

final class FilePreviewSourceCommentTextView: NSTextView, ThemeRefreshing {
  func refreshTheme() { font = IbudoTheme.uiFont(size: 12) }

  var onCommit: (Bool) -> Void = { _ in }
  var onEscape: () -> Void = {}
  var onMarkedTextChange: (Bool) -> Void = { _ in }
  var reportsMarkedTextChanges = true
  private var requestedFocusNonce: UInt64 = 0
  private var fulfilledFocusNonce: UInt64 = 0

  func requestFocus(_ nonce: UInt64) {
    requestedFocusNonce = nonce
    acquireFocusIfNeeded()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    acquireFocusIfNeeded()
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 {
      onEscape()
      return
    }
    let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
    if event.keyCode == 36,
      modifiers == .command || (modifiers.isEmpty && !hasMarkedText())
    {
      onCommit(hasMarkedText())
      return
    }
    super.keyDown(with: event)
  }

  override func setMarkedText(
    _ string: Any,
    selectedRange: NSRange,
    replacementRange: NSRange
  ) {
    super.setMarkedText(
      string,
      selectedRange: selectedRange,
      replacementRange: replacementRange
    )
    if reportsMarkedTextChanges {
      onMarkedTextChange(hasMarkedText())
    }
  }

  override func unmarkText() {
    super.unmarkText()
    if reportsMarkedTextChanges {
      onMarkedTextChange(hasMarkedText())
    }
  }

  private func acquireFocusIfNeeded() {
    guard requestedFocusNonce != fulfilledFocusNonce, let window else { return }
    if window.makeFirstResponder(self) {
      fulfilledFocusNonce = requestedFocusNonce
    }
  }
}
