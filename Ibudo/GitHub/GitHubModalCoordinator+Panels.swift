import AppKit
import IbudoAppShell
import IbudoCore

extension GitHubModalCoordinator {
  func makeCreatePanel(_ request: GitHubCreateModalRequest) -> NSPanel {
    let panel = panel(title: "Create Pull Request", height: 430)
    guard let content = panel.contentView else { return panel }
    addLabel(
      "\(request.presentation.repositoryTitle) · \(request.presentation.headTitle)",
      frame: NSRect(x: 24, y: 370, width: 472, height: 22), to: content,
      identifier: "github-create-context")
    let title = NSTextField(string: "")
    title.frame = NSRect(x: 24, y: 320, width: 472, height: 26)
    title.placeholderString = "Title"
    title.setAccessibilityIdentifier("github-create-title")
    title.delegate = self
    content.addSubview(title)
    titleForTesting = title

    let body = NSTextView(frame: NSRect(x: 24, y: 205, width: 472, height: 95))
    body.setAccessibilityIdentifier("github-create-body")
    body.isRichText = false
    body.delegate = self
    body.font = .systemFont(ofSize: 12)
    body.layer?.borderWidth = 1
    content.addSubview(body)
    bodyForTesting = body

    let base = NSTextField(string: request.presentation.defaultBaseRefName)
    base.frame = NSRect(x: 24, y: 160, width: 225, height: 26)
    base.placeholderString = "Base branch"
    base.setAccessibilityIdentifier("github-create-base")
    base.delegate = self
    content.addSubview(base)
    baseForTesting = base

    let draft = NSButton(checkboxWithTitle: "Draft", target: nil, action: nil)
    draft.frame = NSRect(x: 265, y: 160, width: 90, height: 26)
    draft.state = .off
    draft.target = self
    draft.action = #selector(createFormDidChange)
    draft.setAccessibilityIdentifier("github-create-draft")
    content.addSubview(draft)
    draftForTesting = draft

    if !request.presentation.remoteNames.isEmpty {
      let remote = NSPopUpButton(frame: NSRect(x: 24, y: 115, width: 225, height: 26))
      remote.addItem(withTitle: "Select remote…")
      remote.lastItem?.isEnabled = false
      remote.addItems(withTitles: request.presentation.remoteNames)
      if let selected = request.presentation.selectedRemoteName {
        remote.selectItem(withTitle: selected)
      } else {
        remote.selectItem(at: 0)
      }
      remote.target = self
      remote.action = #selector(createFormDidChange)
      remote.setAccessibilityIdentifier("github-create-remote")
      content.addSubview(remote)
      remoteForTesting = remote
    }
    addFeedback(y: 70, to: content, identifier: "github-create-feedback")
    addButtons(
      submitTitle: request.presentation.consequenceTitle, y: 20, to: content,
      submitIdentifier: "github-create-submit")
    createFormDidChange()
    return panel
  }

  func makeMergePanel(_ request: GitHubMergeModalRequest) -> NSPanel {
    let panel = panel(title: "Merge Pull Request", height: 390)
    guard let content = panel.contentView else { return panel }
    let presentation = request.presentation
    addLabel(
      "\(presentation.targetTitle)\nBase: \(presentation.baseTitle)\nHead: \(presentation.headTitle)",
      frame: NSRect(x: 24, y: 300, width: 472, height: 60), to: content,
      identifier: "github-merge-context")

    if presentation.allowedMethods.isEmpty {
      addLabel(
        presentation.queueStatusTitle ?? "Merge queue method is fixed.",
        frame: NSRect(x: 24, y: 260, width: 472, height: 24), to: content,
        identifier: "github-merge-queue-status")
    } else {
      let method = NSPopUpButton(frame: NSRect(x: 24, y: 255, width: 220, height: 28))
      method.addItems(withTitles: presentation.allowedMethods.map(\.displayTitle))
      if let selected = presentation.selectedMethod,
        let index = presentation.allowedMethods.firstIndex(of: selected)
      {
        method.selectItem(at: index)
      }
      method.setAccessibilityIdentifier("github-merge-method")
      content.addSubview(method)
      methodForTesting = method
    }

    let local = checkbox(
      "Delete local head",
      enabled: presentation.canDeleteLocalHead
        && !presentation.requiresSwitchForLocalDeletion,
      y: 210, identifier: "github-merge-delete-local", content: content)
    local.target = self
    local.action = #selector(mergeFormDidChange)
    deleteLocalForTesting = local
    let remote = checkbox(
      "Delete remote head", enabled: presentation.canDeleteRemoteHead,
      y: 175, identifier: "github-merge-delete-remote", content: content)
    deleteRemoteForTesting = remote
    let switchControl = checkbox(
      "Switch branch", enabled: !presentation.switchTargets.isEmpty,
      y: 140, identifier: "github-merge-switch", content: content)
    switchControl.target = self
    switchControl.action = #selector(mergeFormDidChange)
    switchForTesting = switchControl
    if !presentation.switchTargets.isEmpty {
      let targets = NSPopUpButton(frame: NSRect(x: 200, y: 138, width: 220, height: 26))
      targets.addItems(withTitles: presentation.switchTargets)
      if let selected = presentation.selectedSwitchTarget {
        targets.selectItem(withTitle: selected)
      }
      targets.target = self
      targets.action = #selector(mergeFormDidChange)
      targets.isEnabled = false
      targets.setAccessibilityIdentifier("github-merge-switch-target")
      content.addSubview(targets)
      switchTargetForTesting = targets
    }
    addFeedback(y: 72, to: content, identifier: "github-merge-feedback")
    addButtons(
      submitTitle: presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge",
      y: 20, to: content, submitIdentifier: "github-merge-submit")
    submitButtonForTesting?.isEnabled = presentation.isSubmissionEnabled
    mergeFormDidChange()
    return panel
  }

  func makeConfirmationPanel(_ request: GitHubConfirmationModalRequest) -> NSPanel {
    let panel = panel(title: request.prompt.title, height: 240)
    guard let content = panel.contentView else { return panel }
    addLabel(
      request.prompt.message, frame: NSRect(x: 24, y: 105, width: 472, height: 92),
      to: content, identifier: "github-confirmation-message")
    addFeedback(y: 68, to: content, identifier: "github-confirmation-feedback")
    addButtons(
      submitTitle: "Confirm", y: 20, to: content,
      submitIdentifier: "github-confirmation-submit")
    return panel
  }

  func createValue() -> GitHubCreatePullRequestFormValue {
    let remoteName = remoteForTesting.flatMap { popup in
      popup.indexOfSelectedItem > 0 ? popup.titleOfSelectedItem : nil
    }
    return GitHubCreatePullRequestFormValue(
      title: titleForTesting?.stringValue ?? "",
      body: bodyForTesting?.string ?? "",
      baseRefName: baseForTesting?.stringValue ?? "",
      draft: draftForTesting?.state == .on,
      remoteName: remoteName)
  }

  func applyCreateValue(_ value: GitHubCreatePullRequestFormValue) {
    titleForTesting?.stringValue = value.title
    bodyForTesting?.string = value.body
    baseForTesting?.stringValue = value.baseRefName
    draftForTesting?.state = value.draft ? .on : .off
    if let remoteName = value.remoteName {
      remoteForTesting?.selectItem(withTitle: remoteName)
    }
  }

  func mergeValue() -> GitHubMergePullRequestFormValue {
    let presentation = mergeRequest?.presentation
    let method: GitHubMergeMethod? = methodForTesting.flatMap { popup in
      guard let presentation,
        presentation.allowedMethods.indices.contains(popup.indexOfSelectedItem)
      else { return nil }
      return presentation.allowedMethods[popup.indexOfSelectedItem]
    }
    return GitHubMergePullRequestFormValue(
      method: method,
      deleteLocalHead: deleteLocalForTesting?.state == .on,
      deleteRemoteHead: deleteRemoteForTesting?.state == .on,
      switchTarget: switchForTesting?.state == .on
        ? switchTargetForTesting?.titleOfSelectedItem : nil)
  }

  private func panel(title: String, height: CGFloat) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: height),
      styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = title
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    let content = NSView(frame: panel.contentView?.bounds ?? .zero)
    content.autoresizingMask = [.width, .height]
    panel.contentView = content
    return panel
  }

  private func addLabel(
    _ value: String, frame: NSRect, to content: NSView, identifier: String
  ) {
    let field = NSTextField(wrappingLabelWithString: value)
    field.frame = frame
    field.setAccessibilityIdentifier(identifier)
    content.addSubview(field)
    detailForTesting = field
  }

  private func addFeedback(y: CGFloat, to content: NSView, identifier: String) {
    let field = NSTextField(wrappingLabelWithString: "")
    field.frame = NSRect(x: 24, y: y, width: 472, height: 34)
    field.textColor = .systemRed
    field.isHidden = true
    field.setAccessibilityIdentifier(identifier)
    content.addSubview(field)
    feedbackForTesting = field
  }

  private func addButtons(
    submitTitle: String, y: CGFloat, to content: NSView, submitIdentifier: String
  ) {
    let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelAction))
    cancel.frame = NSRect(x: 310, y: y, width: 86, height: 32)
    cancel.keyEquivalent = "\u{1b}"
    cancel.setAccessibilityIdentifier("github-modal-cancel")
    content.addSubview(cancel)
    cancelButtonForTesting = cancel
    let submit = NSButton(title: submitTitle, target: self, action: #selector(submitAction))
    submit.frame = NSRect(x: 402, y: y, width: 94, height: 32)
    submit.keyEquivalent = "\r"
    submit.setAccessibilityIdentifier(submitIdentifier)
    content.addSubview(submit)
    submitButtonForTesting = submit
  }

  private func checkbox(
    _ title: String, enabled: Bool, y: CGFloat, identifier: String, content: NSView
  ) -> NSButton {
    let control = NSButton(checkboxWithTitle: title, target: nil, action: nil)
    control.frame = NSRect(x: 24, y: y, width: 170, height: 26)
    control.state = .off
    control.isEnabled = enabled
    control.setAccessibilityIdentifier(identifier)
    content.addSubview(control)
    return control
  }

  @objc private func submitAction() { submitForTesting() }
  @objc private func cancelAction() { cancelForTesting() }
}

extension GitHubModalCoordinator: NSTextFieldDelegate, NSTextViewDelegate {
  func controlTextDidChange(_ notification: Notification) {
    createFormDidChange()
  }

  func textDidChange(_ notification: Notification) {
    createFormDidChange()
  }
}

extension GitHubMergeMethod {
  fileprivate var displayTitle: String {
    switch self {
    case .mergeCommit: "Merge commit"
    case .squash: "Squash"
    case .rebase: "Rebase"
    }
  }
}
