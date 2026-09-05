import AppKit
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

public enum FilePreviewSourceCommentMutationResult: Equatable, Sendable {
  case updated
  case invalidComment
  case stalePreview
  case commentNotFound
}

public struct FilePreviewSourceCommentAddRequest: Sendable {
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: LocalFileLocation
  public let lineRange: ComposerSourceLineRange
  public let selectedText: String
  public let commentText: String

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: LocalFileLocation,
    lineRange: ComposerSourceLineRange,
    selectedText: String,
    commentText: String
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.lineRange = lineRange
    self.selectedText = selectedText
    self.commentText = commentText
  }
}

public struct FilePreviewSourceCommentEditRequest: Sendable {
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: LocalFileLocation
  public let commentID: ComposerSourceCommentID
  public let commentText: String

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: LocalFileLocation,
    commentID: ComposerSourceCommentID,
    commentText: String
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.commentID = commentID
    self.commentText = commentText
  }
}

public struct FilePreviewSourceCommentDeleteRequest: Sendable {
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let location: LocalFileLocation
  public let commentID: ComposerSourceCommentID

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: LocalFileLocation,
    commentID: ComposerSourceCommentID
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.location = location
    self.commentID = commentID
  }
}

@MainActor
public struct FilePreviewSourceCommentActions {
  public let add: (FilePreviewSourceCommentAddRequest) -> FilePreviewSourceCommentMutationResult
  public let update: (FilePreviewSourceCommentEditRequest) -> FilePreviewSourceCommentMutationResult
  public let delete:
    (FilePreviewSourceCommentDeleteRequest) -> FilePreviewSourceCommentMutationResult

  public init(
    add: @escaping (FilePreviewSourceCommentAddRequest) -> FilePreviewSourceCommentMutationResult,
    update:
      @escaping (FilePreviewSourceCommentEditRequest) -> FilePreviewSourceCommentMutationResult,
    delete:
      @escaping (FilePreviewSourceCommentDeleteRequest) -> FilePreviewSourceCommentMutationResult
  ) {
    self.add = add
    self.update = update
    self.delete = delete
  }

  public static let unavailable = FilePreviewSourceCommentActions(
    add: { _ in .stalePreview },
    update: { _ in .stalePreview },
    delete: { _ in .stalePreview }
  )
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
  case entry(location: LocalFileLocation, entry: FilePreviewSourceCommentEntry)
  case management(location: LocalFileLocation, logicalLine: Int)

  var location: LocalFileLocation {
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
  let comments: [ComposerSourceComment]
  let actions: FilePreviewSourceCommentActions
  let maximumHeight: CGFloat
  let close: (Bool) -> Void
  @State private var entryText = ""
  @State private var editingID: ComposerSourceCommentID?
  @State private var editingText = ""
  @State private var validationMessage: String?
  @State private var editorFocusNonce: UInt64 = 1
  @State private var entryHasMarkedText = false
  @State private var editHasMarkedText = false

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    presentation: FilePreviewSourceCommentsPresentation,
    comments: [ComposerSourceComment],
    actions: FilePreviewSourceCommentActions,
    maximumHeight: CGFloat = 480,
    close: @escaping (Bool) -> Void
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.presentation = presentation
    self.comments = comments
    self.actions = actions
    self.maximumHeight = maximumHeight
    self.close = close
  }

  public var body: some View {
    Group {
      switch presentation {
      case .entry(_, let entry):
        ScrollView {
          entryView(entry)
        }
      case .management:
        managementView
      }
    }
    .frame(maxHeight: max(0, maximumHeight - 20), alignment: .leading)
    .padding(10)
    .frame(maxHeight: maximumHeight, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .background(FilePreviewSourceCommentPanelAccessibilityView())
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    .shadow(radius: 5)
    .onExitCommand {
      if editingID != nil {
        cancelEdit()
      } else {
        close(true)
      }
    }
  }

  private func entryView(_ entry: FilePreviewSourceCommentEntry) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(displayPath)
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
      Text(entry.lineRange.label)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(excerpt(entry.selectedText))
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(4)
      if entry.selectedTextWasTruncated {
        FilePreviewSourceCommentNotice(
          message: "Selected source truncated to 65,536 UTF-8 bytes",
          accessibilityIdentifier: "file-preview-source-comment-truncation-warning"
        )
      }
      FilePreviewSourceCommentEditor(
        text: $entryText,
        hasMarkedText: $entryHasMarkedText,
        accessibilityIdentifier: "file-preview-source-comment-entry-editor",
        focusRequestNonce: editorFocusNonce,
        onCommit: add,
        onEscape: { close(true) }
      )
      .frame(minHeight: 72)
      feedback
      HStack {
        Spacer()
        FilePreviewSourceCommentButton(
          title: "Cancel",
          accessibilityIdentifier: "file-preview-source-comment-cancel"
        ) { close(true) }
        FilePreviewSourceCommentButton(
          title: "Add",
          accessibilityIdentifier: "file-preview-source-comment-add"
        ) { add(hasMarkedText: entryHasMarkedText) }
      }
    }
  }

  private var managementView: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Source comments")
        .font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
            managementRow(comment, index: index)
          }
        }
      }
      .frame(maxHeight: max(72, maximumHeight - 100))
      feedback
      HStack {
        Spacer()
        FilePreviewSourceCommentButton(
          title: "Close",
          accessibilityIdentifier: "file-preview-source-comment-close"
        ) { close(true) }
      }
    }
  }

  private func managementRow(_ comment: ComposerSourceComment, index: Int) -> some View {
    let spokenValue = managementSpokenValue(comment, index: index)
    return VStack(alignment: .leading, spacing: 5) {
      Text(comment.lineRange.label)
        .font(.caption)
        .foregroundStyle(.secondary)
      if editingID == comment.id {
        FilePreviewSourceCommentEditor(
          text: $editingText,
          hasMarkedText: $editHasMarkedText,
          accessibilityIdentifier: "file-preview-source-comment-edit-editor-\(index)",
          focusRequestNonce: editorFocusNonce,
          onCommit: saveEdit,
          onEscape: cancelEdit
        )
        .frame(minHeight: 58)
        HStack {
          FilePreviewSourceCommentButton(
            title: "Cancel",
            accessibilityIdentifier: "file-preview-source-comment-edit-cancel-\(index)",
            accessibilityLabel: "Cancel editing \(spokenValue)",
            accessibilityValue: spokenValue
          ) { cancelEdit() }
          FilePreviewSourceCommentButton(
            title: "Save",
            accessibilityIdentifier: "file-preview-source-comment-save-\(index)",
            accessibilityLabel: "Save \(spokenValue)",
            accessibilityValue: spokenValue
          ) { saveEdit(hasMarkedText: editHasMarkedText) }
        }
      } else {
        Text(comment.commentText)
          .lineLimit(3)
        HStack {
          FilePreviewSourceCommentButton(
            title: "Edit",
            accessibilityIdentifier: "file-preview-source-comment-edit-\(index)",
            accessibilityLabel: "Edit \(spokenValue)",
            accessibilityValue: spokenValue,
            isEnabled: editingID == nil,
            focusRequestNonce: index == 0 ? 1 : 0,
            nextFocusAccessibilityIdentifier: "file-preview-source-comment-delete-\(index)"
          ) { beginEditing(comment) }
          FilePreviewSourceCommentButton(
            title: "Delete",
            accessibilityIdentifier: "file-preview-source-comment-delete-\(index)",
            accessibilityLabel: "Delete \(spokenValue)",
            accessibilityValue: spokenValue,
            isEnabled: editingID == nil,
            isDestructive: true
          ) { delete(comment) }
        }
      }
    }
    .padding(.vertical, 4)
    .background(
      FilePreviewSourceCommentRowAccessibilityView(
        index: index,
        label: spokenValue,
        value: spokenValue
      )
    )
  }

  private func managementSpokenValue(
    _ comment: ComposerSourceComment,
    index: Int
  ) -> String {
    "Comment \(index + 1) of \(comments.count), \(presentation.location.path), \(comment.lineRange.label), \(comment.commentText)"
  }

  @ViewBuilder
  private var feedback: some View {
    if let validationMessage {
      FilePreviewSourceCommentFeedback(message: validationMessage)
    }
  }

  var displayPath: String {
    ComposerSourceComment.displayPath(for: presentation.location)
  }

  private func excerpt(_ text: String) -> String {
    let bounded = String(text.prefix(600))
    return bounded == text ? bounded : bounded + "..."
  }

  private func add(hasMarkedText: Bool) {
    guard !hasMarkedText else { return }
    guard case .entry(let location, let entry) = presentation else { return }
    let trimmed = entryText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      validationMessage = "Enter a comment."
      return
    }
    let result = actions.add(
      FilePreviewSourceCommentAddRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        location: location,
        lineRange: entry.lineRange,
        selectedText: entry.selectedText,
        commentText: entryText
      ))
    handle(result, closeOnUpdate: true)
  }

  private func beginEditing(_ comment: ComposerSourceComment) {
    guard editingID == nil else { return }
    editingID = comment.id
    editingText = comment.commentText
    editHasMarkedText = false
    validationMessage = nil
    editorFocusNonce &+= 1
  }

  private func cancelEdit() {
    editingID = nil
    editingText = ""
    editHasMarkedText = false
    validationMessage = nil
  }

  private func saveEdit(hasMarkedText: Bool) {
    guard !hasMarkedText, let editingID else { return }
    let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      validationMessage = "Enter a comment."
      return
    }
    let result = actions.update(
      FilePreviewSourceCommentEditRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        location: presentation.location,
        commentID: editingID,
        commentText: editingText
      ))
    if result == .updated {
      cancelEdit()
    } else {
      handle(result, closeOnUpdate: false)
    }
  }

  private func delete(_ comment: ComposerSourceComment) {
    guard editingID == nil else { return }
    let result = actions.delete(
      FilePreviewSourceCommentDeleteRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        location: presentation.location,
        commentID: comment.id
      ))
    handle(result, closeOnUpdate: true)
  }

  private func handle(
    _ result: FilePreviewSourceCommentMutationResult,
    closeOnUpdate: Bool
  ) {
    switch result {
    case .updated:
      validationMessage = nil
      if closeOnUpdate { close(true) }
    case .invalidComment:
      validationMessage = "Enter a valid comment."
    case .stalePreview:
      validationMessage = "This source preview is no longer current."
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
  var isEnabled = true
  var isDestructive = false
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
    button.setAccessibilityIdentifier(accessibilityIdentifier)
    button.setAccessibilityLabel(accessibilityLabel ?? title)
    button.setAccessibilityValue(accessibilityValue)
    if isDestructive {
      button.contentTintColor = .systemRed
    }
    return button
  }

  func updateNSView(_ button: FilePreviewSourceCommentFocusableButton, context: Context) {
    button.title = title
    button.isEnabled = isEnabled
    button.setAccessibilityLabel(accessibilityLabel ?? title)
    button.setAccessibilityValue(accessibilityValue)
    context.coordinator.action = action
    button.nextFocusAccessibilityIdentifier = nextFocusAccessibilityIdentifier
    button.requestFocus(focusRequestNonce)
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

private final class FilePreviewSourceCommentFocusableButton: NSButton {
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
    let field = NSTextField(labelWithString: message)
    field.textColor = .systemRed
    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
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
    let field = NSTextField(labelWithString: message)
    field.textColor = .secondaryLabelColor
    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    field.maximumNumberOfLines = 2
    field.setAccessibilityIdentifier(accessibilityIdentifier)
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    field.stringValue = message
  }
}

final class FilePreviewSourceCommentTextView: NSTextView {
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
    if event.keyCode == 36,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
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
