import AppKit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@MainActor
final class BrowserPaneViewModelTests: XCTestCase {
  func testChromeModelDefinesExactControlsAndRequestAwareDisabledState() {
    let request = request(workspaceTabID: "tab-1", paneID: "pane-1")
    var checkedRequests: [ActionRequest] = []

    XCTAssertEqual(
      BrowserPaneChromeModel.primaryActions.map(\.actionID.rawValue),
      ["browser.back", "browser.forward", "browser.reload"])
    XCTAssertEqual(
      BrowserPaneChromeModel.trailingActions.map(\.actionID.rawValue),
      [
        "browser.copy_url", "browser.focus_address_bar", "browser.focus_webview",
        "browser.open_externally",
      ])
    let allActions =
      BrowserPaneChromeModel.primaryActions + BrowserPaneChromeModel.trailingActions
    XCTAssertEqual(
      allActions.map {
        $0.isEnabled(renderRequest: request, availabilityRevision: 7) { action in
          checkedRequests.append(action)
          return action.id == "browser.reload" || action.id == "browser.open_externally"
        }
      },
      [false, false, true, false, false, false, true])
    XCTAssertEqual(
      checkedRequests,
      allActions.map { $0.request(renderRequest: request) })
  }

  func testChromeModelKeepsRenderedPaneTargetsDistinct() {
    let first = request(workspaceTabID: "tab-1", paneID: "pane-1")
    let second = request(workspaceTabID: "tab-2", paneID: "pane-2")

    for action in BrowserPaneChromeModel.primaryActions + BrowserPaneChromeModel.trailingActions {
      XCTAssertEqual(
        action.request(renderRequest: first).payload,
        ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")])
      XCTAssertEqual(
        action.request(renderRequest: second).payload,
        ["workspace_tab_id": .string("tab-2"), "pane_id": .string("pane-2")])
    }
  }

  func testAddressEditFocusClaimDispatchesTargetedPaneFocusWithoutAddressRecursion() {
    let renderRequest = request(workspaceTabID: "tab-1", paneID: "pane-1")
    var dispatched: [ActionRequest] = []

    let result = BrowserPaneInteractionModel.claimPaneFocus(renderRequest: renderRequest) {
      dispatched.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: $0.id))
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(
      dispatched,
      [
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
          ])
      ])
    XCTAssertFalse(dispatched.contains { $0.id == "browser.focus_address_bar" })
  }

  func testAddressFocusRegistrySelectsAllAndRejectsStaleOrWrongWindow() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = NSTextField(string: "https://example.com/private")
    let otherField = NSTextField(string: "https://other.example")
    window.contentView?.addSubview(field)
    window.contentView?.addSubview(otherField)
    let generation = registry.register(field, for: "pane-one")
    _ = registry.register(otherField, for: "pane-two")

    XCTAssertEqual(
      registry.focus(paneID: "pane-one", intendedWindowID: String(window.windowNumber)),
      .focused)
    XCTAssertEqual(field.currentEditor()?.selectedRange.length, field.stringValue.utf16.count)
    XCTAssertFalse(window.firstResponder === otherField)
    field.currentEditor()?.selectedRange = NSRange(location: 2, length: 3)
    XCTAssertEqual(
      registry.focus(paneID: "pane-one", intendedWindowID: String(window.windowNumber)),
      .focused)
    XCTAssertEqual(field.currentEditor()?.selectedRange.length, field.stringValue.utf16.count)
    XCTAssertEqual(registry.focus(paneID: "pane-one", intendedWindowID: "99999"), .stale)

    registry.unregister(paneID: "pane-one", generation: generation)
    XCTAssertEqual(
      registry.focus(paneID: "pane-one", intendedWindowID: String(window.windowNumber)),
      .stale)
    XCTAssertEqual(registry.focus(paneID: "never-rendered", intendedWindowID: nil), .missing)
  }

  func testAddressFocusRequestLeavesAFieldBeingEditedAlone() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let field = BrowserAddressTextField(string: "")
    window.contentView?.addSubview(field)
    var text = ""
    var isFocused = false
    var claims = 0
    let coordinator = BrowserAddressField.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }), placeholder: "",
      isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
      claimPaneFocus: { claims += 1 }, onSubmit: {})

    coordinator.applyFocusRequest(1, to: field)
    let editor = try XCTUnwrap(field.currentEditor())
    XCTAssertTrue(isFocused)
    XCTAssertEqual(claims, 1)

    editor.insertText("z")
    coordinator.applyFocusRequest(2, to: field)

    XCTAssertEqual(editor.string, "z")
    XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 0))
    XCTAssertEqual(claims, 1)
  }

  func testAddressFocusRegistryReplaysPendingFocusOnAttach() {
    let registry = BrowserAddressFieldFocusRegistry()
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let windowID = String(window.windowNumber)
    let field = BrowserAddressTextField(string: "address")
    XCTAssertEqual(registry.focus(paneID: "pane-one", intendedWindowID: windowID), .missing)
    field.updateFocusRegistration(paneID: "pane-one", registry: registry)

    window.contentView?.addSubview(field)

    XCTAssertTrue(registry.isFocusRealized(paneID: "pane-one", intendedWindowID: windowID))
  }

  func testAddressFocusRegistryReplaysPendingFocusWithoutAnIntendedWindow() {
    let registry = BrowserAddressFieldFocusRegistry()
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let field = BrowserAddressTextField(string: "address")
    XCTAssertEqual(registry.focus(paneID: "pane-one", intendedWindowID: nil), .missing)
    field.updateFocusRegistration(paneID: "pane-one", registry: registry)

    window.contentView?.addSubview(field)

    XCTAssertTrue(
      registry.isFocusRealized(paneID: "pane-one", intendedWindowID: String(window.windowNumber)))
  }

  func testAddressFocusRegistryDiscardsCancelledFocusOnAttach() {
    let registry = BrowserAddressFieldFocusRegistry()
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let windowID = String(window.windowNumber)
    let field = BrowserAddressTextField(string: "address")
    field.updateFocusRegistration(paneID: "pane-one", registry: registry)
    XCTAssertEqual(registry.focus(paneID: "pane-one", intendedWindowID: windowID), .stale)
    registry.cancelPendingFocus()

    window.contentView?.addSubview(field)

    XCTAssertFalse(registry.isFocusRealized(paneID: "pane-one", intendedWindowID: windowID))
  }

  func testAddressFocusRegistryPreservesReplacementAndReportsRejectedFocus() {
    let registry = BrowserAddressFieldFocusRegistry()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let oldField = NSTextField(string: "old")
    let newField = NSTextField(string: "new")
    window.contentView?.addSubview(oldField)
    window.contentView?.addSubview(newField)
    let oldGeneration = registry.register(oldField, for: "pane-one")
    _ = registry.register(newField, for: "pane-one")
    registry.unregister(paneID: "pane-one", generation: oldGeneration)

    XCTAssertEqual(
      registry.focus(paneID: "pane-one", intendedWindowID: String(window.windowNumber)),
      .focused)
    XCTAssertTrue(newField.currentEditor() === window.firstResponder)

    let rejectingWindow = RejectingBrowserAddressWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let rejectedField = NSTextField(string: "rejected")
    rejectingWindow.contentView?.addSubview(rejectedField)
    _ = registry.register(rejectedField, for: "pane-rejected")
    XCTAssertEqual(
      registry.focus(
        paneID: "pane-rejected",
        intendedWindowID: String(rejectingWindow.windowNumber)),
      .rejected)
  }

  func testAddressAvailabilityIsWindowAwareAndAddressFieldRebindsRegistrations() {
    let firstRegistry = BrowserAddressFieldFocusRegistry()
    let secondRegistry = BrowserAddressFieldFocusRegistry()
    let firstWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let secondWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = BrowserAddressTextField(string: "address")
    firstWindow.contentView?.addSubview(field)
    field.updateFocusRegistration(paneID: "pane-one", registry: firstRegistry)

    XCTAssertEqual(
      firstRegistry.status(
        for: "pane-one", intendedWindowID: String(firstWindow.windowNumber)),
      .installed)
    XCTAssertEqual(
      firstRegistry.status(
        for: "pane-one", intendedWindowID: String(secondWindow.windowNumber)),
      .stale)

    let replacement = NSTextField(string: "replacement")
    firstWindow.contentView?.addSubview(replacement)
    _ = firstRegistry.register(replacement, for: "pane-one")
    secondWindow.contentView?.addSubview(field)
    field.updateFocusRegistration(paneID: "pane-two", registry: secondRegistry)

    XCTAssertEqual(
      firstRegistry.status(
        for: "pane-one", intendedWindowID: String(firstWindow.windowNumber)),
      .installed)
    XCTAssertEqual(firstRegistry.status(for: "pane-two"), .missing)
    XCTAssertEqual(
      secondRegistry.status(
        for: "pane-two", intendedWindowID: String(secondWindow.windowNumber)),
      .installed)
  }

  func testAddressSubmissionDispatchesRawTextWithCapturedTarget() {
    var viewModel = BrowserPaneViewModel(request: request())
    var requests: [ActionRequest] = []

    viewModel.addressText = "  example.com/docs  "
    viewModel.submitAddress {
      requests.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: $0.id))
    }

    XCTAssertEqual(
      requests,
      [
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
            "url": .string("  example.com/docs  "),
          ])
      ]
    )
    XCTAssertNil(viewModel.validationMessage)
    XCTAssertEqual(viewModel.addressText, "  example.com/docs  ")
  }

  func testSuccessfulSubmissionAdoptsCanonicalAddressFromContextUpdate() throws {
    var viewModel = BrowserPaneViewModel(request: request())
    viewModel.addressText = "swift url components"
    let canonicalURL = try XCTUnwrap(
      URL(string: "https://duckduckgo.com/?q=swift%20url%20components"))
    let snapshot = BrowserRuntimeNavigationSnapshot(
      navigationGeneration: 1,
      currentURL: canonicalURL)
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: { snapshot })
    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: canonicalURL)),
      runtimeSnapshot: snapshot)

    XCTAssertEqual(viewModel.addressText, canonicalURL.absoluteString)
    XCTAssertEqual(viewModel.canonicalAddressRevision, 1)
  }

  func testSuccessfulSubmissionWithoutNavigationRestoresCurrentCanonicalAddress() throws {
    let currentURL = try XCTUnwrap(URL(string: "https://example.com/current"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: currentURL)))
    viewModel.addressText = "mailto:user@example.com"

    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: { nil },
      unchangedNavigationCanonicalURL: { currentURL })

    XCTAssertEqual(viewModel.addressText, currentURL.absoluteString)
    XCTAssertEqual(viewModel.canonicalAddressRevision, 1)
  }

  func testCanonicalSubmissionUpdatesActiveFieldEditorWithoutEndingEditing() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = BrowserAddressTextField(string: "swift url components")
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())
    let text = AddressTextBox("swift url components")
    let coordinator = BrowserAddressField.Coordinator(
      text: Binding(get: { text.value }, set: { text.value = $0 }),
      placeholder: "Search or enter URL",
      isFocused: .constant(true),
      claimPaneFocus: {},
      onSubmit: {})
    let canonical = "https://duckduckgo.com/?q=swift%20url%20components"

    text.value = canonical
    coordinator.applyCanonicalAddressRevision(1, to: field)

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertEqual(field.stringValue, canonical)
    XCTAssertEqual(editor.string, canonical)
    coordinator.controlTextDidEndEditing(
      Notification(
        name: NSControl.textDidEndEditingNotification,
        object: field))
    XCTAssertEqual(text.value, canonical)
  }

  func testUnrelatedContextUpdateKeepsActiveManualAddressEditAndRevision() throws {
    let initialURL = try XCTUnwrap(URL(string: "https://example.com"))
    let metadataURL = try XCTUnwrap(URL(string: "https://example.com/metadata"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: initialURL)))
    viewModel.addressText = "manual edit"

    viewModel.update(
      request: request(
        context: BrowserPaneContext(
          currentURL: metadataURL,
          isLoading: true,
          estimatedProgress: 0.5)), isAddressEditing: true)

    XCTAssertEqual(viewModel.addressText, "manual edit")
    XCTAssertEqual(viewModel.canonicalAddressRevision, 0)
  }

  func testEditAfterAcceptedSubmissionCancelsPendingCanonicalAdoption() throws {
    let initialURL = try XCTUnwrap(URL(string: "https://example.com"))
    let canonicalURL = try XCTUnwrap(URL(string: "https://example.com/search?q=swift"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: initialURL)))
    viewModel.addressText = "swift"
    let snapshot = BrowserRuntimeNavigationSnapshot(
      navigationGeneration: 1,
      currentURL: canonicalURL)
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: { snapshot })

    viewModel.addressText = "new manual edit"
    viewModel.update(
      request: request(
        context: BrowserPaneContext(
          currentURL: initialURL,
          isLoading: true)), isAddressEditing: true)
    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: canonicalURL)),
      runtimeSnapshot: snapshot,
      isAddressEditing: true)

    XCTAssertEqual(viewModel.addressText, "new manual edit")
    XCTAssertEqual(viewModel.canonicalAddressRevision, 0)
  }

  func testCanonicalAdoptionRequiresExactAcceptedNavigationSnapshot() throws {
    let initialURL = try XCTUnwrap(URL(string: "https://example.com"))
    let firstURL = try XCTUnwrap(URL(string: "https://example.com/a"))
    let secondURL = try XCTUnwrap(URL(string: "https://example.com/b"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: initialURL)))

    viewModel.addressText = "A"
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: {
        BrowserRuntimeNavigationSnapshot(navigationGeneration: 1, currentURL: firstURL)
      })
    viewModel.addressText = "B"
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: {
        BrowserRuntimeNavigationSnapshot(navigationGeneration: 2, currentURL: secondURL)
      })

    let liveSecond = BrowserRuntimeNavigationSnapshot(
      navigationGeneration: 2,
      currentURL: secondURL)
    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: firstURL)),
      runtimeSnapshot: liveSecond,
      isAddressEditing: true)

    XCTAssertEqual(viewModel.addressText, "B")
    XCTAssertEqual(viewModel.canonicalAddressRevision, 0)

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: secondURL)),
      runtimeSnapshot: liveSecond,
      isAddressEditing: true)

    XCTAssertEqual(viewModel.addressText, secondURL.absoluteString)
    XCTAssertEqual(viewModel.canonicalAddressRevision, 1)
  }

  func testCanonicalAdoptionIsHarmlessWhenAcceptedURLIsUnchanged() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let snapshot = BrowserRuntimeNavigationSnapshot(
      navigationGeneration: 2,
      currentURL: url)
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: url)))
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: { snapshot })

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: url)),
      runtimeSnapshot: snapshot)

    XCTAssertEqual(viewModel.addressText, url.absoluteString)
    XCTAssertEqual(viewModel.canonicalAddressRevision, 1)
  }

  func testSameURLSubmissionDoesNotDiscardFirstLaterNormalNavigationUpdate() throws {
    let rootURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
    let docsURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/docs/"))
    let redirectedURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/docs/latest"))
    var viewModel = BrowserPaneViewModel(
      request: request(context: BrowserPaneContext(currentURL: rootURL)))
    viewModel.submitAddress(
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      acceptedSubmissionSnapshot: {
        BrowserRuntimeNavigationSnapshot(navigationGeneration: 1, currentURL: rootURL)
      })

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: docsURL, canGoBack: true)),
      runtimeSnapshot: BrowserRuntimeNavigationSnapshot(
        navigationGeneration: 2,
        currentURL: docsURL))
    XCTAssertEqual(viewModel.addressText, docsURL.absoluteString)

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: rootURL, canGoForward: true)),
      runtimeSnapshot: BrowserRuntimeNavigationSnapshot(
        navigationGeneration: 3,
        currentURL: rootURL))
    XCTAssertEqual(viewModel.addressText, rootURL.absoluteString)

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: docsURL, canGoBack: true)),
      runtimeSnapshot: BrowserRuntimeNavigationSnapshot(
        navigationGeneration: 4,
        currentURL: docsURL))
    XCTAssertEqual(viewModel.addressText, docsURL.absoluteString)

    viewModel.update(
      request: request(context: BrowserPaneContext(currentURL: redirectedURL, canGoBack: true)),
      runtimeSnapshot: BrowserRuntimeNavigationSnapshot(
        navigationGeneration: 4,
        currentURL: redirectedURL))
    XCTAssertEqual(viewModel.addressText, redirectedURL.absoluteString)
  }

  func testDispatchFailureIsBoundedInline() {
    var viewModel = BrowserPaneViewModel(request: request())
    let message = String(repeating: "x", count: BrowserPaneError.maximumMessageLength + 20)

    viewModel.addressText = "example.com"
    viewModel.submitAddress { _ in
      .unavailable(ActionUnavailable(reason: message, diagnosticCode: "browser_unavailable"))
    }

    XCTAssertEqual(
      viewModel.validationMessage, String(message.prefix(BrowserPaneError.maximumMessageLength)))
  }

  func testAddressFieldSubmitDisplaysAcceptedCanonicalURL() {
    var text = "swift url components"
    let textBinding = Binding(
      get: { text },
      set: { text = $0 }
    )
    let coordinator = BrowserAddressField.Coordinator(
      text: textBinding,
      placeholder: "Search or enter URL",
      isFocused: .constant(true),
      claimPaneFocus: {},
      onSubmit: {
        text = "https://duckduckgo.com/?q=swift%20url%20components"
      }
    )
    let textField = NSTextField(string: text)

    coordinator.submit(textField)

    XCTAssertEqual(
      textField.stringValue,
      "https://duckduckgo.com/?q=swift%20url%20components"
    )
  }

  func testFocusedEmptyPaneRequestsAddressFocus() {
    let viewModel = BrowserPaneViewModel(request: request(isKeyboardFocused: true))

    XCTAssertTrue(viewModel.shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus)
  }

  func testFocusedLoadedPaneDoesNotRequestAddressFocus() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    let viewModel = BrowserPaneViewModel(
      request: request(
        context: BrowserPaneContext(currentURL: url),
        isKeyboardFocused: true
      )
    )

    XCTAssertFalse(viewModel.shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus)
  }

  private func request(
    workspaceTabID: WorkspaceTabID = "tab-1",
    paneID: PaneContentID = "pane-1",
    context: BrowserPaneContext = BrowserPaneContext(),
    isKeyboardFocused: Bool = true
  ) -> PaneContentRenderRequest {
    PaneContentRenderRequest(
      workspaceTabID: workspaceTabID,
      paneContentID: paneID,
      displayIndex: 1,
      title: "Browser",
      kind: .browser,
      paneContent: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .browser,
        browserContext: context,
        fallbackTitle: "Browser"
      ),
      isKeyboardFocused: isKeyboardFocused
    )
  }
}

private final class RejectingBrowserAddressWindow: NSWindow {
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    false
  }
}

private final class AddressTextBox {
  var value: String

  init(_ value: String) {
    self.value = value
  }
}
