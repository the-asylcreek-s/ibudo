import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore

struct BrowserPaneViewModel: Equatable {
  private struct PendingCanonicalSubmission: Equatable {
    let acceptedSnapshot: BrowserRuntimeNavigationSnapshot
    let submittedAddress: String
  }

  private(set) var request: PaneContentRenderRequest
  private(set) var context: BrowserPaneContext
  var addressText: String
  private(set) var validationMessage: String?
  private(set) var canonicalAddressRevision = 0
  private var pendingCanonicalSubmission: PendingCanonicalSubmission?

  init(request: PaneContentRenderRequest) {
    self.request = request
    context = request.paneContent.browserContext ?? BrowserPaneContext()
    let address = context.currentURL?.absoluteString ?? ""
    addressText = address
  }

  var title: String {
    BrowserPaneTitleResolver.title(
      userTitleOverride: request.paneContent.titleOverride,
      context: context,
      fallbackPaneTitle: request.title
    )
  }

  var statusMessage: String? {
    validationMessage ?? context.lastError?.message ?? context.portNotice
  }

  var shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus: Bool {
    request.isKeyboardFocused && context.currentURL == nil
  }

  mutating func update(
    request: PaneContentRenderRequest,
    runtimeSnapshot: BrowserRuntimeNavigationSnapshot? = nil,
    isAddressEditing: Bool = false
  ) {
    self.request = request
    context = request.paneContent.browserContext ?? BrowserPaneContext()
    let address = context.currentURL?.absoluteString ?? ""
    if let pendingCanonicalSubmission {
      if addressText != pendingCanonicalSubmission.submittedAddress {
        clearPendingCanonicalSubmission()
      } else if runtimeSnapshot != pendingCanonicalSubmission.acceptedSnapshot {
        clearPendingCanonicalSubmission()
      } else if address
        == pendingCanonicalSubmission.acceptedSnapshot.currentURL?.absoluteString
      {
        addressText = address
        canonicalAddressRevision += 1
        clearPendingCanonicalSubmission()
      }
    }
    if pendingCanonicalSubmission == nil, !isAddressEditing {
      addressText = address
    }
  }

  mutating func submitAddress(
    dispatch: (ActionRequest) -> ActionDispatchResult,
    acceptedSubmissionSnapshot: () -> BrowserRuntimeNavigationSnapshot? = { nil },
    unchangedNavigationCanonicalURL: () -> URL? = { nil }
  ) {
    let action = BrowserPaneActionRequestFactory.request(
      "browser.open_url",
      renderRequest: request,
      url: addressText
    )

    switch dispatch(action) {
    case .succeeded:
      validationMessage = nil
      if let snapshot = acceptedSubmissionSnapshot() {
        pendingCanonicalSubmission = PendingCanonicalSubmission(
          acceptedSnapshot: snapshot,
          submittedAddress: addressText)
      } else {
        clearPendingCanonicalSubmission()
        if let canonicalURL = unchangedNavigationCanonicalURL() {
          addressText = canonicalURL.absoluteString
          canonicalAddressRevision += 1
        }
      }
    case .unavailable(let unavailable):
      clearPendingCanonicalSubmission()
      reject(unavailable.reason)
    case .failed(let failure):
      clearPendingCanonicalSubmission()
      reject(failure.message)
    case .requiresConfirmation(let prompt):
      clearPendingCanonicalSubmission()
      reject(prompt.message)
    }
  }

  private mutating func reject(_ message: String) {
    validationMessage = String(message.prefix(BrowserPaneError.maximumMessageLength))
  }

  private mutating func clearPendingCanonicalSubmission() {
    pendingCanonicalSubmission = nil
  }
}
