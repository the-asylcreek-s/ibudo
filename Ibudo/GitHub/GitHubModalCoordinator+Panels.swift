import AppKit
import IbudoAppShell
import SwiftUI

extension GitHubModalCoordinator {
  func makeCreatePanel(_ request: GitHubCreateModalRequest) -> NSPanel {
    let state = GitHubCreatePullRequestFormState(
      presentation: request.presentation, isLoading: request.isLoading)
    createStateForTesting = state
    let view = GitHubCreatePullRequestFormView(
      state: state,
      changed: { [weak self] in self?.createFormDidChange() },
      selectionChanged: { [weak self] in self?.createSelectionDidChange() },
      searchMetadata: request.searchMetadata,
      submit: { [weak self] in self?.submitForTesting() },
      cancel: { [weak self] in self?.cancelForTesting() })
    createSelectionDidChange()
    return panel(title: "Create Pull Request", width: 760, height: 460, rootView: view)
  }

  func makeMergePanel(_ request: GitHubMergeModalRequest) -> NSPanel {
    let state = GitHubMergePullRequestFormState(
      presentation: request.presentation, isLoading: request.isLoading)
    mergeStateForTesting = state
    let view = GitHubMergePullRequestFormView(
      state: state,
      changed: { [weak self] in self?.mergeFormDidChange() },
      submit: { [weak self] in self?.submitForTesting() },
      cancel: { [weak self] in self?.cancelForTesting() })
    mergeFormDidChange()
    return panel(
      title: "Merge Pull Request", width: 520, height: 300, rootView: view, fitsContent: true)
  }

  func makeConfirmationPanel(_ request: GitHubConfirmationModalRequest) -> NSPanel {
    let state = GitHubPullRequestConfirmationFormState(
      title: request.prompt.title,
      message: request.prompt.message)
    confirmationStateForTesting = state
    let view = GitHubPullRequestConfirmationFormView(
      state: state,
      submit: { [weak self] in self?.submitForTesting() },
      cancel: { [weak self] in self?.cancelForTesting() })
    return panel(
      title: request.prompt.title, width: 520, height: 240, rootView: view, fitsContent: true)
  }

  func createValue() -> GitHubCreatePullRequestFormValue {
    createStateForTesting?.value
      ?? GitHubCreatePullRequestFormValue(
        title: "", body: "", baseRefName: "", draft: false, remoteName: nil)
  }

  func applyCreateValue(_ value: GitHubCreatePullRequestFormValue) {
    createStateForTesting?.apply(value)
  }

  func mergeValue() -> GitHubMergePullRequestFormValue {
    mergeStateForTesting?.value
      ?? GitHubMergePullRequestFormValue(
        method: nil, deleteLocalHead: false, deleteRemoteHead: false, switchTarget: nil)
  }

  private func panel<Content: View>(
    title: String, width: CGFloat, height: CGFloat, rootView: Content,
    fitsContent: Bool = false
  ) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    panel.title = title
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    let hosting = NSHostingController(
      rootView: rootView.ignoresSafeArea(.container, edges: .top)
    )
    // The sheet follows its content, for example when loading finishes.
    if fitsContent { hosting.sizingOptions = [.preferredContentSize] }
    panel.contentViewController = hosting
    let fitted = fitsContent ? hosting.view.fittingSize.height : 0
    panel.setFrame(
      NSRect(x: 0, y: 0, width: width, height: fitted > 0 ? fitted : height),
      display: false
    )
    return panel
  }
}
