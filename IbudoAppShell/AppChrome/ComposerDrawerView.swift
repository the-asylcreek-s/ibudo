import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI

public typealias ComposerFocusTraceRecorder =
  @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void

struct ComposerDrawerView: View {
  enum Control {
    case toggleSize
    case copy
    case clear
    case hide
    case send
  }

  let model: AppShellComposerModel
  let updateDraftBody: (String) -> Void
  var removeSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in }
  var openSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in }
  let removeAllSourceComments: (WorkspaceTabID) -> Void
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let recordFocusTrace: ComposerFocusTraceRecorder
  let focusRequests: ComposerFocusRequestTracker
  @State private var inputFocused = false
  @State private var pendingFocusRequest: ComposerFocusRequestKey?

  private var draftBinding: Binding<String> {
    Binding(
      get: { model.draftBody },
      set: { bodyText in updateDraftBody(bodyText) }
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      ResizeHandle(axis: .horizontal)

      HStack(spacing: 8) {
        Text(model.targetLabel)
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)

        Spacer(minLength: 0)

        HStack(spacing: 2) {
          IconActionButton(systemName: "doc.on.doc", tooltip: "Copy Formatted Composer Text") {
            _ = dispatch(.copy)
          }
          .disabled(!model.canCopy)

          IconActionButton(
            systemName: model.toggleSizeSymbolName,
            tooltip: model.drawerState == .compact ? "Expand Composer" : "Compact Composer"
          ) {
            _ = dispatch(.toggleSize)
          }

          IconActionButton(systemName: "trash", tooltip: "Clear Composer") {
            _ = dispatch(.clear)
          }

          IconActionButton(systemName: "xmark", tooltip: "Hide Composer") {
            _ = dispatch(.hide)
          }
        }
        .iconButtonGroup()
      }
      .frame(height: 34)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      VStack(spacing: 8) {
        ComposerDraftTextEditor(
          workspaceTabID: model.workspaceTabID,
          text: draftBinding,
          isFocused: $inputFocused,
          pendingFocusRequest: $pendingFocusRequest,
          focusRequests: focusRequests,
          onFocusRequestCompleted: confirmFocusRequest,
          dispatchAction: dispatchAction,
          recordFocusTrace: recordFocusTrace
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

        HStack(spacing: 8) {
          ComposerSourceCommentsView(
            workspaceTabID: model.workspaceTabID,
            rows: model.sourceCommentRows,
            remove: removeSourceComment,
            open: openSourceComment,
            removeAll: removeAllSourceComments
          )

          VStack(alignment: .leading, spacing: 2) {
            Text(model.targetDetail)
              .font(AppChromeStyle.labelFont(size: 11))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(1)

            if let inlineErrorText = model.inlineErrorText {
              Text(inlineErrorText)
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(IbudoTheme.error)
                .lineLimit(2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          Button {
            _ = dispatch(.send)
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "paperplane.fill")
              Text("Send")
            }
            .frame(height: AppChromeStyle.controlHeight)
            .padding(.horizontal, 10)
          }
          .buttonStyle(.plain)
          .disabled(!model.canSend)
          .opacity(model.canSend ? 1 : 0.45)
          .pointingHandCursor()
        }
      }
      .padding(AppChromeStyle.innerPadding)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
    .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: -8)
    .composerFocusRequest(
      workspaceTabID: model.workspaceTabID,
      isVisible: model.isVisible,
      nonce: model.focusRequestNonce,
      focusRequests: focusRequests,
      pendingFocusRequest: $pendingFocusRequest,
      recordFocusTrace: recordFocusTrace
    )
    .onDisappear {
      recordFocusTrace(
        composerFocusAttributes(
          phase: "drawer_disappear",
          workspaceTabID: model.workspaceTabID,
          nonce: model.focusRequestNonce,
          draftBody: model.draftBody,
          isFocused: inputFocused
        ),
        .succeeded
      )
      inputFocused = false
      pendingFocusRequest = nil
    }
  }

  func dispatch(_ control: Control) -> ActionDispatchResult {
    dispatchAction(actionRequest(for: control))
  }

  func actionRequest(for control: Control) -> ActionRequest {
    switch control {
    case .toggleSize:
      ActionRequest(id: model.toggleSizeActionID)
    case .copy:
      ActionRequest(id: "composer.copy")
    case .clear:
      ActionRequest(id: "composer.clear")
    case .hide:
      ActionRequest(id: "composer.toggle")
    case .send:
      ActionRequest(id: "composer.send")
    }
  }

  func confirmFocusRequest(_ request: ComposerFocusRequestKey, didFocus: Bool) {
    if focusRequests.confirmFocus(
      workspaceTabID: request.workspaceTabID,
      nonce: request.nonce,
      didFocus: didFocus
    ) {
      recordFocusTrace(
        composerFocusAttributes(
          phase: "focus_request_confirmed",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: model.draftBody,
          didFocus: didFocus,
          isFocused: inputFocused
        ),
        .succeeded
      )
    }
    if didFocus, pendingFocusRequest == request {
      pendingFocusRequest = nil
    }
  }
}

extension View {
  func composerFocusRequest(
    workspaceTabID: WorkspaceTabID,
    isVisible: Bool,
    nonce: Int,
    focusRequests: ComposerFocusRequestTracker,
    pendingFocusRequest: Binding<ComposerFocusRequestKey?>,
    recordFocusTrace: @escaping ComposerFocusTraceRecorder = { _, _ in }
  ) -> some View {
    task(id: ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)) {
      let shouldRequestFocus = await MainActor.run {
        focusRequests.shouldRequestFocus(
          workspaceTabID: workspaceTabID,
          isVisible: isVisible,
          nonce: nonce
        )
      }
      guard
        shouldRequestFocus
      else {
        await MainActor.run {
          recordFocusTrace(
            composerFocusAttributes(
              phase: "focus_request_skipped",
              workspaceTabID: workspaceTabID,
              nonce: nonce,
              isVisible: isVisible
            ),
            .succeeded
          )
        }
        return
      }
      await MainActor.run {
        recordFocusTrace(
          composerFocusAttributes(
            phase: "focus_request_pending_set",
            workspaceTabID: workspaceTabID,
            nonce: nonce,
            isVisible: isVisible
          ),
          .succeeded
        )
        pendingFocusRequest.wrappedValue = ComposerFocusRequestKey(
          workspaceTabID: workspaceTabID,
          nonce: nonce
        )
      }
    }
  }
}

struct ComposerFocusRequestKey: Hashable {
  let workspaceTabID: WorkspaceTabID
  let nonce: Int
}

final class ComposerFocusRequestTracker {
  private var consumedRequests: Set<ComposerFocusRequestKey> = []

  init() {}

  func shouldRequestFocus(workspaceTabID: WorkspaceTabID, isVisible: Bool, nonce: Int) -> Bool {
    let request = ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)
    return isVisible && nonce > 0 && !consumedRequests.contains(request)
  }

  func confirmFocus(
    workspaceTabID: WorkspaceTabID,
    nonce: Int,
    didFocus: Bool
  ) -> Bool {
    guard didFocus else {
      return false
    }
    let request = ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)
    guard nonce > 0, !consumedRequests.contains(request) else {
      return false
    }
    consumedRequests.insert(request)
    return true
  }

  func contains(_ request: ComposerFocusRequestKey) -> Bool {
    consumedRequests.contains(request)
  }
}

struct ComposerDraftTextEditor: NSViewRepresentable {
  let workspaceTabID: WorkspaceTabID
  @Binding var text: String
  @Binding var isFocused: Bool
  @Binding var pendingFocusRequest: ComposerFocusRequestKey?
  let focusRequests: ComposerFocusRequestTracker
  let onFocusRequestCompleted: (ComposerFocusRequestKey, Bool) -> Void
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let recordFocusTrace: ComposerFocusTraceRecorder

  func makeCoordinator() -> Coordinator {
    Coordinator(
      workspaceTabID: workspaceTabID,
      text: $text,
      isFocused: $isFocused,
      pendingFocusRequest: $pendingFocusRequest,
      focusRequests: focusRequests,
      onFocusRequestCompleted: onFocusRequestCompleted,
      dispatchAction: dispatchAction,
      recordFocusTrace: recordFocusTrace
    )
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.backgroundColor = .clear
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true

    let textView = ComposerDraftNSTextView()
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.containerSize = NSSize(
      width: scrollView.contentSize.width,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.textContainer?.widthTracksTextView = true
    textView.textContainerInset = NSSize(width: 8, height: 8)
    textView.drawsBackground = false
    textView.refreshTheme()
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.delegate = context.coordinator
    textView.string = text
    textView.placeholder = "Return to paste into the focused pane · Shift-Return for a new line"
    textView.dispatchAction = dispatchAction
    textView.workspaceTabID = workspaceTabID
    textView.recordFocusTrace = recordFocusTrace
    textView.onWindowAttached = { [weak coordinator = context.coordinator, weak textView] in
      guard let coordinator, let textView else {
        return
      }
      coordinator.requestPendingFocus(from: textView)
    }
    context.coordinator.textView = textView
    scrollView.documentView = textView

    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? ComposerDraftNSTextView else {
      return
    }
    context.coordinator.text = $text
    context.coordinator.isFocused = $isFocused
    context.coordinator.pendingFocusRequest = $pendingFocusRequest
    context.coordinator.focusRequests = focusRequests
    context.coordinator.onFocusRequestCompleted = onFocusRequestCompleted
    context.coordinator.dispatchAction = dispatchAction
    context.coordinator.workspaceTabID = workspaceTabID
    context.coordinator.recordFocusTrace = recordFocusTrace
    textView.refreshTheme()
    textView.placeholder = "Return to paste into the focused pane · Shift-Return for a new line"
    textView.dispatchAction = dispatchAction
    textView.workspaceTabID = workspaceTabID
    textView.recordFocusTrace = recordFocusTrace
    textView.onWindowAttached = { [weak coordinator = context.coordinator, weak textView] in
      guard let coordinator, let textView else {
        return
      }
      coordinator.requestPendingFocus(from: textView)
    }
    if textView.string != text {
      textView.string = text
      textView.needsDisplay = true
    }
    context.coordinator.requestPendingFocus(from: textView)
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var workspaceTabID: WorkspaceTabID
    var text: Binding<String>
    var isFocused: Binding<Bool>
    var pendingFocusRequest: Binding<ComposerFocusRequestKey?>
    var focusRequests: ComposerFocusRequestTracker
    var onFocusRequestCompleted: (ComposerFocusRequestKey, Bool) -> Void
    var dispatchAction: (ActionRequest) -> ActionDispatchResult
    var recordFocusTrace: ComposerFocusTraceRecorder
    var lastDraftWasEmpty: Bool?
    weak var textView: NSTextView?

    init(
      workspaceTabID: WorkspaceTabID,
      text: Binding<String>,
      isFocused: Binding<Bool>,
      pendingFocusRequest: Binding<ComposerFocusRequestKey?>,
      focusRequests: ComposerFocusRequestTracker,
      onFocusRequestCompleted: @escaping (ComposerFocusRequestKey, Bool) -> Void,
      dispatchAction: @escaping (ActionRequest) -> ActionDispatchResult,
      recordFocusTrace: @escaping ComposerFocusTraceRecorder
    ) {
      self.workspaceTabID = workspaceTabID
      self.text = text
      self.isFocused = isFocused
      self.pendingFocusRequest = pendingFocusRequest
      self.focusRequests = focusRequests
      self.onFocusRequestCompleted = onFocusRequestCompleted
      self.dispatchAction = dispatchAction
      self.recordFocusTrace = recordFocusTrace
      self.lastDraftWasEmpty = text.wrappedValue.isEmpty
    }

    @MainActor func requestPendingFocus(from textView: NSTextView) {
      guard let request = pendingFocusRequest.wrappedValue else {
        return
      }
      guard let window = textView.window else {
        return
      }
      if focusRequests.contains(request) {
        pendingFocusRequest.wrappedValue = nil
        recordFocusTrace(
          composerFocusAttributes(
            phase: "consumed_pending_focus_cleared",
            workspaceTabID: request.workspaceTabID,
            nonce: request.nonce,
            draftBody: textView.string,
            window: window,
            firstResponderAfter: window.firstResponder
          ),
          .succeeded
        )
        return
      }
      let before = window.firstResponder
      recordFocusTrace(
        composerFocusAttributes(
          phase: "pending_focus_attempt",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: textView.string,
          window: window,
          firstResponderBefore: before
        ),
        .succeeded
      )
      let didFocus = window.firstResponder === textView || window.makeFirstResponder(textView)
      recordFocusTrace(
        composerFocusAttributes(
          phase: "pending_focus_result",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: textView.string,
          window: window,
          firstResponderBefore: before,
          firstResponderAfter: window.firstResponder,
          didFocus: didFocus
        ),
        didFocus ? .succeeded : .failed
      )
      if didFocus {
        pendingFocusRequest.wrappedValue = nil
        isFocused.wrappedValue = true
        onFocusRequestCompleted(request, true)
      }
    }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else {
        return
      }
      text.wrappedValue = textView.string
      textView.needsDisplay = true
      let draftIsEmpty = textView.string.isEmpty
      defer {
        lastDraftWasEmpty = draftIsEmpty
      }
      guard lastDraftWasEmpty != draftIsEmpty else {
        return
      }
      recordFocusTrace(
        composerFocusAttributes(
          phase: "draft_empty_state_changed",
          workspaceTabID: workspaceTabID,
          draftBody: textView.string,
          window: textView.window,
          firstResponderAfter: textView.window?.firstResponder,
          isFocused: isFocused.wrappedValue
        ),
        .succeeded
      )
    }

    func textDidBeginEditing(_ notification: Notification) {
      isFocused.wrappedValue = true
      recordFocusTrace(
        composerFocusAttributes(
          phase: "text_did_begin_editing",
          workspaceTabID: workspaceTabID,
          draftBody: (notification.object as? NSTextView)?.string,
          window: (notification.object as? NSTextView)?.window,
          firstResponderAfter: (notification.object as? NSTextView)?.window?.firstResponder,
          isFocused: true
        ),
        .succeeded
      )
    }

    func textDidEndEditing(_ notification: Notification) {
      isFocused.wrappedValue = false
      recordFocusTrace(
        composerFocusAttributes(
          phase: "text_did_end_editing",
          workspaceTabID: workspaceTabID,
          draftBody: (notification.object as? NSTextView)?.string,
          window: (notification.object as? NSTextView)?.window,
          firstResponderAfter: (notification.object as? NSTextView)?.window?.firstResponder,
          isFocused: false
        ),
        .succeeded
      )
    }
  }
}

final class ComposerDraftNSTextView: NSTextView, ComposerOwnedTextInputResponder, ThemeRefreshing {
  /// Runs on every SwiftUI update, and assigning the font or colors makes the text view re-lay out
  /// and redraw even when they match, so only changes are applied.
  func refreshTheme() {
    let newFont = IbudoTheme.uiFont(size: 13)
    if font != newFont { font = newFont }
    let foreground = IbudoTheme.nsForeground
    let newTextColor = foreground.withAlphaComponent(0.90)
    if textColor != newTextColor { textColor = newTextColor }
    if insertionPointColor != foreground { insertionPointColor = foreground }
  }

  convenience init() {
    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    let textContainer = NSTextContainer(
      containerSize: NSSize(
        width: CGFloat.greatestFiniteMagnitude,
        height: CGFloat.greatestFiniteMagnitude
      )
    )
    textStorage.addLayoutManager(layoutManager)
    layoutManager.addTextContainer(textContainer)
    self.init(frame: .zero, textContainer: textContainer)
  }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    super.init(frame: frameRect, textContainer: container)
    disableAutomaticTextChanges()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    disableAutomaticTextChanges()
  }

  var placeholder = "" {
    didSet {
      guard placeholder != oldValue else { return }
      needsDisplay = true
    }
  }

  var dispatchAction: (ActionRequest) -> ActionDispatchResult = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Action dispatch unavailable",
        diagnosticCode: "dispatch_unavailable"
      )
    )
  }
  var workspaceTabID: WorkspaceTabID?
  var recordFocusTrace: ComposerFocusTraceRecorder = { _, _ in }
  var onWindowAttached: (() -> Void)?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      recordTextViewFocusTrace(phase: "view_attached_to_window", status: .succeeded)
      onWindowAttached?()
    } else {
      recordTextViewFocusTrace(phase: "view_detached_from_window", status: .succeeded)
    }
  }

  override func becomeFirstResponder() -> Bool {
    let before = window?.firstResponder
    let result = super.becomeFirstResponder()
    recordTextViewFocusTrace(
      phase: "become_first_responder",
      firstResponderBefore: before,
      firstResponderAfter: window?.firstResponder,
      status: result ? .succeeded : .failed
    )
    return result
  }

  override func resignFirstResponder() -> Bool {
    let before = window?.firstResponder
    let result = super.resignFirstResponder()
    recordTextViewFocusTrace(
      phase: "resign_first_responder",
      firstResponderBefore: before,
      firstResponderAfter: window?.firstResponder,
      status: result ? .succeeded : .failed
    )
    return result
  }

  override func keyDown(with event: NSEvent) {
    switch ComposerDraftTextKeyRouter.action(
      keyCode: event.keyCode,
      modifierFlags: event.modifierFlags,
      hasMarkedText: hasMarkedText()
    ) {
    case .send:
      _ = dispatchAction(ActionRequest(id: "composer.send"))
    case .hide:
      _ = dispatchAction(ActionRequest(id: "composer.toggle"))
    case .insertNewline:
      insertText("\n", replacementRange: selectedRange())
    case .native:
      super.keyDown(with: event)
    }
  }

  private func recordTextViewFocusTrace(
    phase: String,
    firstResponderBefore: NSResponder? = nil,
    firstResponderAfter: NSResponder? = nil,
    status: RuntimeTraceStatus
  ) {
    guard let workspaceTabID else {
      return
    }
    recordFocusTrace(
      composerFocusAttributes(
        phase: phase,
        workspaceTabID: workspaceTabID,
        draftBody: string,
        window: window,
        firstResponderBefore: firstResponderBefore,
        firstResponderAfter: firstResponderAfter,
        didFocus: window?.firstResponder === self,
        isFocused: window?.firstResponder === self
      ),
      status
    )
  }

  private func disableAutomaticTextChanges() {
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticTextCompletionEnabled = false
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)

    guard string.isEmpty, !placeholder.isEmpty else {
      return
    }

    let origin = NSPoint(
      x: textContainerInset.width + 5,
      y: textContainerInset.height
    )
    placeholder.draw(
      at: origin,
      withAttributes: [
        .font: font ?? IbudoTheme.uiFont(size: 13),
        .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.40),
      ]
    )
  }
}

@MainActor func composerFocusAttributes(
  phase: String,
  workspaceTabID: WorkspaceTabID,
  nonce: Int? = nil,
  draftBody: String? = nil,
  window: NSWindow? = nil,
  firstResponderBefore: NSResponder? = nil,
  firstResponderAfter: NSResponder? = nil,
  didFocus: Bool? = nil,
  isFocused: Bool? = nil,
  isVisible: Bool? = nil
) -> [String: RuntimeTraceAttributeValue] {
  var attributes: [String: RuntimeTraceAttributeValue] = [
    "focus.phase": .string(phase),
    "focus.owner.requested": .string("composer"),
    "composer.workspace_tab.id": .string(workspaceTabID.rawValue),
    "window.id": window.map { .string(String($0.windowNumber)) } ?? .null,
  ]
  attributes["composer.focus_request.nonce"] = nonce.map { .number(Double($0)) } ?? .null
  attributes["composer.draft.length"] = draftBody.map { .number(Double($0.count)) } ?? .null
  attributes["composer.draft.is_empty"] = draftBody.map { .bool($0.isEmpty) } ?? .null
  attributes["composer.did_focus"] = didFocus.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["composer.is_focused_binding"] =
    isFocused.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["composer.is_visible"] = isVisible.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["appkit.first_responder.before.class"] =
    firstResponderBefore.map { .string(String(describing: type(of: $0))) } ?? .null
  attributes["appkit.first_responder.after.class"] =
    firstResponderAfter.map { .string(String(describing: type(of: $0))) } ?? .null
  return attributes
}

enum ComposerDraftTextKeyAction: Equatable {
  case send
  case hide
  case insertNewline
  case native
}

enum ComposerDraftTextKeyRouter {
  static func action(
    keyCode: UInt16,
    modifierFlags: NSEvent.ModifierFlags,
    hasMarkedText: Bool
  ) -> ComposerDraftTextKeyAction {
    let modifiers =
      modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)
    // Escape during IME composition cancels the composition instead.
    if keyCode == 53, !hasMarkedText, modifiers.isEmpty {
      return .hide
    }
    guard keyCode == 36, !hasMarkedText else {
      return .native
    }

    if modifiers.isEmpty {
      return .send
    }

    if !modifiers.isDisjoint(with: [.shift, .option])
      && modifiers.subtracting([.shift, .option]).isEmpty
    {
      return .insertNewline
    }

    return .native
  }
}
