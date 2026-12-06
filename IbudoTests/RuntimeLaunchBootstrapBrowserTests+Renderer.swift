import Combine
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI
import WebKit
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testRepeatedCanonicalTargetedNavigationSucceedsWhenFocusedAndNonfocused() throws {
    for startsFocused in [true, false] {
      let factory = TestBrowserWebViewFactory()
      let scheduler = RepeatedNavigationPersistenceScheduler()
      let runtime = try Self.runtime(
        browserWebViewFactory: factory,
        sessionPersistenceScheduler: scheduler)
      let pane = try prepareBrowserPane(in: runtime)
      let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
      let webView = try XCTUnwrap(factory.webViews.first)
      let window = NSWindow()
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = webView.hostView
      runtime.focusTransitionCoordinator.bindMainWindow(window)
      _ = runtime.focusPaneKeyboardOwner(
        pane.id, tabID: runtime.workspaceTabStore.selectedTabID,
        context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber)),
        reason: .paneFocusAction)
      let terminal = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind.isTerminalLike })
      if !startsFocused {
        XCTAssertEqual(
          runtime.focusPaneKeyboardOwner(
            terminal.id,
            tabID: runtime.workspaceTabStore.selectedTabID,
            context: runtime.currentActionContext(),
            reason: .paneFocusAction),
          .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
      }
      let generationBeforeDispatch = handle.navigationSnapshot.navigationGeneration
      let loadCountBeforeDispatch = webView.loadCount
      let persistenceBeforeDispatch = scheduler.scheduleCount

      let result = runtime.actionDispatcher.dispatch(
        targetedOpenURL("https://example.com", pane: pane, runtime: runtime),
        context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber)))

      let selectedTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
      let selectedSlot = try XCTUnwrap(
        selectedTab.layoutState.slotRecords.first {
          $0.id == selectedTab.layoutState.selectedSlotID
        })
      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
      XCTAssertEqual(runtime.browserPanes().count, 1)
      XCTAssertTrue(runtime.browserRuntimeStore.handle(for: pane.id) === handle)
      XCTAssertEqual(factory.webViews.count, 1)
      XCTAssertEqual(webView.loadCount, loadCountBeforeDispatch + 1)
      XCTAssertEqual(
        handle.navigationSnapshot.navigationGeneration,
        generationBeforeDispatch + 1)
      XCTAssertEqual(handle.navigationSnapshot.currentURL?.absoluteString, "https://example.com")
      XCTAssertEqual(selectedTab.focusState.selectedPaneContentID, pane.id)
      XCTAssertEqual(selectedSlot.selectedContentID, pane.id)
      XCTAssertEqual(runtime.currentActionContext().keyboardOwnerPane?.id, pane.id)
      // The page is this Mac's own; nothing shared changed.
      XCTAssertEqual(scheduler.scheduleCount, persistenceBeforeDispatch)
    }
  }

  func testTargetedLoadedNavigationPreservesNonDefaultProfileAndHandle() async throws {
    let profileID = try BrowserProfileID("work")
    let requestedProfiles = BrowserRequestedProfiles()
    let provider = BrowserProfileDataStoreProvider { requestedProfileID in
      requestedProfiles.append(requestedProfileID)
      return .available(
        BrowserProfileDataStore(
          profileID: requestedProfileID,
          websiteDataStore: WKWebsiteDataStore.nonPersistent()))
    }
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserProfileDataStoreProvider: provider)
    let createResult = try await runtime.dispatchBrowserOpen(
      ActionRequest(
        id: "browser.open_url",
        payload: [
          "url": .string("example.com/original"),
          "profile_id": .string(profileID.rawValue),
        ]),
      context: runtime.currentActionContext())
    XCTAssertEqual(createResult, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    let pane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(renderRequest(for: pane, in: runtime))
    let originalHandle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))

    let result = runtime.actionDispatcher.dispatch(
      targetedOpenURL("example.com/normalized", pane: pane, runtime: runtime),
      context: runtime.currentActionContext())

    let updatedPane = try XCTUnwrap(runtime.browserPanes().first)
    let updatedHandle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(runtime.browserPanes().count, 1)
    XCTAssertEqual(updatedPane.browserContext?.profileID, profileID)
    XCTAssertEqual(
      updatedPane.browserContext?.currentURL?.absoluteString, "https://example.com/normalized")
    XCTAssertTrue(updatedHandle === originalHandle)
    XCTAssertEqual(factory.webViews.count, 1)
    XCTAssertEqual(factory.configurations.first?.profileID, profileID)
    XCTAssertEqual(factory.configurations.first?.dataStoreProfileID, profileID)
    XCTAssertEqual(requestedProfiles.values, [profileID])
  }

  func testTargetedEmptyNavigationPreparesPreservedNonDefaultProfile() async throws {
    let profileID = try BrowserProfileID("work")
    let requestedProfiles = BrowserRequestedProfiles()
    let provider = BrowserProfileDataStoreProvider { requestedProfileID in
      requestedProfiles.append(requestedProfileID)
      return .available(
        BrowserProfileDataStore(
          profileID: requestedProfileID,
          websiteDataStore: WKWebsiteDataStore.nonPersistent()))
    }
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserProfileDataStoreProvider: provider)
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["profile_id": .string(profileID.rawValue)]),
      context: runtime.currentActionContext())
    let pane = try XCTUnwrap(runtime.browserPanes().first)
    XCTAssertNil(runtime.browserRuntimeStore.handle(for: pane.id))

    let result = runtime.actionDispatcher.dispatch(
      targetedOpenURL("swift url components", pane: pane, runtime: runtime),
      context: runtime.currentActionContext())

    let updatedPane = try XCTUnwrap(runtime.browserPanes().first)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(runtime.browserPanes().count, 1)
    XCTAssertEqual(updatedPane.browserContext?.profileID, profileID)
    XCTAssertEqual(
      updatedPane.browserContext?.currentURL?.absoluteString,
      "https://duckduckgo.com/?q=swift%20url%20components")
    XCTAssertEqual(handle.profileID, profileID)
    XCTAssertEqual(factory.configurations.first?.profileID, profileID)
    XCTAssertEqual(factory.configurations.first?.dataStoreProfileID, profileID)
    XCTAssertEqual(requestedProfiles.values, [profileID])
  }

  func testTargetedEmptyNavigationProfileUnavailableDoesNotMutatePaneOrCreateHandle() async throws {
    let profileID = try BrowserProfileID("unavailable")
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["profile_id": .string(profileID.rawValue)]),
      context: runtime.currentActionContext())
    let originalPane = try XCTUnwrap(runtime.browserPanes().first)
    let originalSelectedPaneID =
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID

    let result = runtime.actionDispatcher.dispatch(
      targetedOpenURL("example.com/rejected", pane: originalPane, runtime: runtime),
      context: runtime.currentActionContext())

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected unavailable result, got \(result)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "browser_profile_unavailable")
    XCTAssertEqual(runtime.browserPanes(), [originalPane])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID,
      originalSelectedPaneID)
    XCTAssertNil(runtime.browserRuntimeStore.handle(for: originalPane.id))
    XCTAssertTrue(factory.webViews.isEmpty)
  }

  func testEmptyPaneFirstSubmissionPreparesExactHandleAndCanonicalizesActiveEditor() async throws {
    let cases = [
      ("example.com/path", "https://example.com/path"),
      ("swift url components", "https://duckduckgo.com/?q=swift%20url%20components"),
    ]

    for (rawAddress, canonicalAddress) in cases {
      let runtime = try Self.runtime()
      let opened = try await runtime.dispatchBrowserOpen(
        ActionRequest(id: "browser.open_url"), context: runtime.currentActionContext())
      XCTAssertEqual(opened, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
      let pane = try XCTUnwrap(runtime.browserPanes().first)
      XCTAssertNil(runtime.browserRuntimeStore.handle(for: pane.id))
      let tabID = runtime.workspaceTabStore.selectedTabID
      var viewModel = BrowserPaneViewModel(
        request: PaneContentRenderRequest(
          workspaceTabID: tabID,
          paneContentID: pane.id,
          displayIndex: pane.displayIndex,
          title: pane.effectiveTitle,
          kind: pane.kind,
          paneContent: pane,
          isKeyboardFocused: true))
      viewModel.addressText = rawAddress
      let text = BrowserAddressTextState(rawAddress)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 100),
        styleMask: .titled,
        backing: .buffered,
        defer: false)
      let field = BrowserAddressTextField(string: rawAddress)
      window.contentView?.addSubview(field)
      XCTAssertTrue(window.makeFirstResponder(field))
      let editor = try XCTUnwrap(field.currentEditor())
      let coordinator = BrowserAddressField.Coordinator(
        text: Binding(get: { text.value }, set: { text.value = $0 }),
        placeholder: "Search or enter URL",
        isFocused: .constant(true),
        claimPaneFocus: {},
        onSubmit: {})

      viewModel.submitAddress(
        dispatch: {
          runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
        },
        acceptedSubmissionSnapshot: {
          runtime.browserRuntimeStore.handle(for: pane.id)?.navigationSnapshot
        })

      let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
      let acceptedPane = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })
      viewModel.update(
        request: PaneContentRenderRequest(
          workspaceTabID: tabID,
          paneContentID: acceptedPane.id,
          displayIndex: acceptedPane.displayIndex,
          title: acceptedPane.effectiveTitle,
          kind: acceptedPane.kind,
          paneContent: acceptedPane,
          isKeyboardFocused: true),
        runtimeSnapshot: handle.navigationSnapshot)
      text.value = viewModel.addressText
      coordinator.applyCanonicalAddressRevision(viewModel.canonicalAddressRevision, to: field)

      XCTAssertEqual(runtime.browserPanes().count, 1)
      XCTAssertEqual(viewModel.addressText, canonicalAddress)
      XCTAssertEqual(field.stringValue, canonicalAddress)
      XCTAssertEqual(editor.string, canonicalAddress)
      XCTAssertTrue(window.firstResponder === editor)
    }
  }

  func testEmptyPaneSubmissionWithoutExactHandleKeepsRawBoundedFailure() {
    let runtime = try? Self.runtime()
    guard let runtime else {
      return XCTFail("Expected runtime")
    }
    let missingPane = PaneContentRecord(
      id: "missing-browser-pane",
      displayIndex: 1,
      kind: .browser,
      browserContext: BrowserPaneContext(),
      fallbackTitle: "Browser")
    var viewModel = BrowserPaneViewModel(
      request: PaneContentRenderRequest(
        workspaceTabID: runtime.workspaceTabStore.selectedTabID,
        paneContentID: missingPane.id,
        displayIndex: missingPane.displayIndex,
        title: missingPane.effectiveTitle,
        kind: missingPane.kind,
        paneContent: missingPane,
        isKeyboardFocused: true))
    let rawAddress = "swift url components"
    viewModel.addressText = rawAddress

    viewModel.submitAddress(
      dispatch: {
        runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
      },
      acceptedSubmissionSnapshot: {
        runtime.browserRuntimeStore.handle(for: missingPane.id)?.navigationSnapshot
      })

    XCTAssertEqual(viewModel.addressText, rawAddress)
    XCTAssertNotNil(viewModel.validationMessage)
    XCTAssertLessThanOrEqual(
      viewModel.validationMessage?.count ?? 0,
      BrowserPaneError.maximumMessageLength)
    XCTAssertNil(runtime.browserRuntimeStore.handle(for: missingPane.id))
  }

  func testEmptyPaneBridgeResolvesPostDispatchExactSnapshot() async throws {
    let runtime = try Self.runtime()
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url"),
      context: runtime.currentActionContext())
    let pane = try XCTUnwrap(runtime.browserPanes().first)
    let tabID = runtime.workspaceTabStore.selectedTabID
    let renderRequest: (PaneContentRecord) -> PaneContentRenderRequest = { pane in
      PaneContentRenderRequest(
        workspaceTabID: tabID,
        paneContentID: pane.id,
        displayIndex: pane.displayIndex,
        title: pane.effectiveTitle,
        kind: pane.kind,
        paneContent: pane,
        isKeyboardFocused: true)
    }
    let dispatch: (ActionRequest) -> ActionDispatchResult = {
      runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
    }
    let snapshot = {
      runtime.browserRuntimeStore.handle(for: pane.id)?.navigationSnapshot
    }
    let host = NSHostingView(
      rootView: BrowserRuntimePaneBridge(
        request: renderRequest(pane),
        runtimeHandle: nil,
        dispatch: dispatch,
        canDispatch: { _ in true },
        navigationSnapshot: snapshot))
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = NSWindow(
      contentRect: host.frame,
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(firstBrowserAddressField(in: host))
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())
    field.stringValue = "example.com/bridge"
    editor.string = field.stringValue

    XCTAssertTrue(field.sendAction(field.action, to: field.target))
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let acceptedPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })
    host.rootView = BrowserRuntimePaneBridge(
      request: renderRequest(acceptedPane),
      runtimeHandle: handle,
      dispatch: dispatch,
      canDispatch: { _ in true },
      navigationSnapshot: snapshot)

    XCTAssertTrue(
      waitForBrowserCondition {
        field.stringValue == "https://example.com/bridge"
          && editor.string == "https://example.com/bridge"
      })
    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertEqual(runtime.browserPanes().count, 1)
  }

  func testHostedBridgeAppliesFirstNavigationAfterSameURLSubmissionAndHistoryUpdates() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let webView = try XCTUnwrap(factory.webViews.first)
    let dispatch: (ActionRequest) -> ActionDispatchResult = {
      runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
    }
    let snapshot = {
      runtime.browserRuntimeStore.handle(for: pane.id)?.navigationSnapshot
    }
    let host = NSHostingView(
      rootView: BrowserRuntimePaneBridge(
        request: renderRequest(for: pane, in: runtime),
        runtimeHandle: handle,
        dispatch: dispatch,
        canDispatch: { _ in true },
        navigationSnapshot: snapshot))
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = NSWindow(
      contentRect: host.frame,
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(firstBrowserAddressField(in: host))
    XCTAssertEqual(field.stringValue, "https://example.com")
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())

    XCTAssertTrue(field.sendAction(field.action, to: field.target))
    XCTAssertEqual(handle.navigationSnapshot.navigationGeneration, 2)
    XCTAssertTrue(window.makeFirstResponder(webView.hostView))
    XCTAssertTrue(waitForBrowserCondition { field.currentEditor() == nil })

    func emit(_ url: String, back: Bool, forward: Bool) throws {
      webView.metadataHandler?(
        BrowserRuntimeMetadata(
          paneContentID: pane.id,
          profileID: .default,
          navigationGeneration: webView.navigationGeneration,
          url: try XCTUnwrap(URL(string: url)),
          title: nil,
          isLoading: false,
          estimatedProgress: 1,
          canGoBack: back,
          canGoForward: forward,
          committed: true))
      let updatedPane = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })
      host.rootView = BrowserRuntimePaneBridge(
        request: renderRequest(for: updatedPane, in: runtime),
        runtimeHandle: handle,
        dispatch: dispatch,
        canDispatch: { _ in true },
        navigationSnapshot: snapshot)
    }

    try emit("https://example.com/docs", back: true, forward: false)
    XCTAssertTrue(
      waitForBrowserCondition {
        field.stringValue == "https://example.com/docs"
      })
    try emit("https://example.com", back: false, forward: true)
    XCTAssertTrue(
      waitForBrowserCondition {
        field.stringValue == "https://example.com"
      })
    try emit("https://example.com/docs", back: true, forward: false)
    XCTAssertTrue(
      waitForBrowserCondition {
        field.stringValue == "https://example.com/docs"
      })
    XCTAssertFalse(window.firstResponder === editor)
  }

  func testHostedBridgeReconcilesLatestNavigationWhenManualAddressEditEnds() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let webView = try XCTUnwrap(factory.webViews.first)
    let dispatch: (ActionRequest) -> ActionDispatchResult = {
      runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
    }
    let snapshot = {
      runtime.browserRuntimeStore.handle(for: pane.id)?.navigationSnapshot
    }
    let requestBox = BrowserRenderRequestBox(renderRequest(for: pane, in: runtime))
    let host = NSHostingView(
      rootView: HostedBrowserRuntimePaneBridge(
        requestBox: requestBox,
        runtimeHandle: handle,
        dispatch: dispatch,
        canDispatch: { _ in true },
        navigationSnapshot: snapshot))
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    let window = NSWindow(
      contentRect: host.frame,
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(firstBrowserAddressField(in: host))
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())
    let coordinator = try XCTUnwrap(field.delegate as? BrowserAddressField.Coordinator)
    coordinator.isFocused.wrappedValue = true
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    field.stringValue = "manual edit"
    editor.string = field.stringValue
    coordinator.controlTextDidChange(
      Notification(
        name: NSControl.textDidChangeNotification,
        object: field))
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    XCTAssertTrue(window.firstResponder === editor)

    webView.metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: pane.id,
        profileID: .default,
        navigationGeneration: webView.navigationGeneration,
        url: try XCTUnwrap(URL(string: "https://example.com/docs")),
        title: nil,
        isLoading: false,
        estimatedProgress: 1,
        canGoBack: true,
        canGoForward: false,
        committed: true))
    let updatedPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })
    requestBox.request = renderRequest(for: updatedPane, in: runtime)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))

    XCTAssertTrue(
      waitForBrowserCondition {
        window.firstResponder === editor && editor.string == "manual edit"
      })
    XCTAssertTrue(window.makeFirstResponder(webView.hostView))
    XCTAssertTrue(
      waitForBrowserCondition {
        field.currentEditor() == nil && field.stringValue == "https://example.com/docs"
      })

    XCTAssertTrue(window.makeFirstResponder(field))
    let secondEditor = try XCTUnwrap(field.currentEditor())
    coordinator.isFocused.wrappedValue = true
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    field.stringValue = "second manual edit"
    secondEditor.string = field.stringValue
    coordinator.controlTextDidChange(
      Notification(
        name: NSControl.textDidChangeNotification,
        object: field))
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    webView.metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: pane.id,
        profileID: .default,
        navigationGeneration: webView.navigationGeneration,
        url: try XCTUnwrap(URL(string: "https://example.com/docs/latest")),
        title: nil,
        isLoading: false,
        estimatedProgress: 1,
        canGoBack: true,
        canGoForward: false,
        committed: true))
    let newestPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })

    XCTAssertTrue(window.makeFirstResponder(webView.hostView))
    XCTAssertTrue(
      waitForBrowserCondition {
        field.currentEditor() == nil && field.stringValue == "second manual edit"
      })
    requestBox.request = renderRequest(for: newestPane, in: runtime)
    XCTAssertTrue(
      waitForBrowserCondition {
        field.stringValue == "https://example.com/docs/latest"
      })
  }

  func testHostedBridgeReevaluatesAvailabilityWhenRendererAttachesAndDetaches() throws {
    let runtime = try Self.runtime()
    let pane = try prepareBrowserPane(in: runtime)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let request = PaneContentRenderRequest(
      workspaceTabID: runtime.workspaceTabStore.selectedTabID,
      paneContentID: pane.id,
      displayIndex: pane.displayIndex,
      title: pane.effectiveTitle,
      kind: pane.kind,
      paneContent: pane,
      isKeyboardFocused: true)
    let observations = BrowserAvailabilityObservations()
    let bridge = BrowserRuntimePaneBridge(
      request: request,
      runtimeHandle: handle,
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      canDispatch: { _ in
        let enabled = handle.webView.hostView.window != nil
        observations.append(enabled)
        return enabled
      })
    let host = NSHostingView(rootView: bridge)
    host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(observations.values.contains(false))

    let window = NSWindow(
      contentRect: host.frame,
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    window.contentView = host
    XCTAssertTrue(waitForBrowserCondition { observations.values.contains(true) })
    let attachedCount = observations.values.count

    let container = try XCTUnwrap(firstBrowserNativeContainer(in: host))
    container.removeFromSuperview()
    XCTAssertTrue(
      waitForBrowserCondition {
        observations.values.dropFirst(attachedCount).contains(false)
      })
    XCTAssertGreaterThan(observations.values.count, attachedCount)
  }

  func testLateBrowserAddressFieldDoesNotTakeFocusAfterComposerClaim() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let runtime = try Self.runtime(browserAddressFocusRegistry: registry)
    let pane = try prepareBrowserPane(in: runtime)
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let windowID = String(window.windowNumber)
    let address = BrowserAddressTextField(string: "address")
    address.updateFocusRegistration(paneID: pane.id, registry: registry)
    XCTAssertEqual(registry.focus(paneID: pane.id, intendedWindowID: windowID), .stale)

    let composer = NSTextField(string: "composer")
    window.contentView?.addSubview(composer)
    XCTAssertTrue(window.makeFirstResponder(composer))
    let composerEditor = try XCTUnwrap(composer.currentEditor())
    XCTAssertEqual(
      runtime.focusTransitionCoordinator.claimFocusOwner(
        .composer,
        context: runtime.currentActionContext(focusedWindowID: windowID),
        reason: .composerAction),
      .succeeded(ActionDispatchReceipt(actionID: "focus.claim")))

    window.contentView?.addSubview(address)

    XCTAssertTrue(window.firstResponder === composerEditor)
    XCTAssertFalse(registry.isFocusRealized(paneID: pane.id, intendedWindowID: windowID))
  }

  func testRendererActionEndpointUsesExactInstalledWindowAndRejectsDetachedHost() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserAddressFocusRegistry: registry)
    let pane = try prepareBrowserPane(in: runtime)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = NSTextField(string: "https://example.com")
    window.contentView?.addSubview(handle.webView.hostView)
    window.contentView?.addSubview(field)
    _ = registry.register(field, for: pane.id)
    let endpoint = BrowserPaneRendererActionEndpoint(
      paneID: pane.id,
      runtimeHandle: handle,
      addressFocusRegistry: registry)
    let windowID = String(window.windowNumber)
    let addressRequest = explicitRequest(
      "browser.focus_address_bar",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id)
    let webViewRequest = explicitRequest(
      "browser.focus_webview",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id)

    XCTAssertEqual(endpoint.focusedWindowID, windowID)
    XCTAssertTrue(
      endpoint.canDispatch(addressRequest) { request, focusedWindowID in
        XCTAssertEqual(focusedWindowID, windowID)
        return runtime.actionDispatcher.canDispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: focusedWindowID))
      })
    XCTAssertTrue(
      endpoint.canDispatch(webViewRequest) { request, focusedWindowID in
        XCTAssertEqual(focusedWindowID, windowID)
        return runtime.actionDispatcher.canDispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: focusedWindowID))
      })
    XCTAssertEqual(
      endpoint.dispatch(addressRequest) { request, focusedWindowID in
        XCTAssertEqual(focusedWindowID, windowID)
        return runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: focusedWindowID))
      },
      .succeeded(ActionDispatchReceipt(actionID: "browser.focus_address_bar")))
    XCTAssertEqual(
      endpoint.dispatch(webViewRequest) { request, focusedWindowID in
        XCTAssertEqual(focusedWindowID, windowID)
        return runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: focusedWindowID))
      },
      .succeeded(ActionDispatchReceipt(actionID: "browser.focus_webview")))

    let wrongWindow = NSWindow()
    let wrongField = NSTextField(string: "wrong")
    wrongWindow.contentView?.addSubview(wrongField)
    XCTAssertFalse(
      runtime.actionDispatcher.canDispatch(
        addressRequest,
        context: runtime.currentActionContext(
          focusedWindowID: String(wrongWindow.windowNumber))))
    handle.webView.hostView.removeFromSuperview()
    XCTAssertNil(endpoint.focusedWindowID)
    XCTAssertFalse(
      endpoint.canDispatch(webViewRequest) { _, _ in
        XCTFail("Detached renderer must not check another window")
        return true
      })
    XCTAssertEqual(
      endpoint.dispatch(webViewRequest) { _, _ in
        XCTFail("Detached renderer must not dispatch into another window")
        return .succeeded(ActionDispatchReceipt(actionID: "browser.focus_webview"))
      },
      .unavailable(
        ActionUnavailable(
          reason: "Browser renderer is no longer attached to a window.",
          diagnosticCode: "browser_renderer_window_missing")))
    XCTAssertFalse(wrongWindow.firstResponder === wrongField)
  }

  func testAcceptedAddressSubmissionCanonicalizesActiveFieldEditorThroughRealAction() throws {
    let runtime = try Self.runtime()
    let pane = try prepareBrowserPane(in: runtime)
    let handle = try XCTUnwrap(runtime.browserRuntimeStore.handle(for: pane.id))
    let tabID = runtime.workspaceTabStore.selectedTabID
    var viewModel = BrowserPaneViewModel(
      request: PaneContentRenderRequest(
        workspaceTabID: tabID,
        paneContentID: pane.id,
        displayIndex: pane.displayIndex,
        title: pane.effectiveTitle,
        kind: pane.kind,
        paneContent: pane,
        isKeyboardFocused: true))
    let firstRawAddress = "swift url components"
    let secondRawAddress = "browser runtime"
    let text = BrowserAddressTextState(firstRawAddress)
    viewModel.addressText = firstRawAddress
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = BrowserAddressTextField(string: firstRawAddress)
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())
    let coordinator = BrowserAddressField.Coordinator(
      text: Binding(get: { text.value }, set: { text.value = $0 }),
      placeholder: "Search or enter URL",
      isFocused: .constant(true),
      claimPaneFocus: {},
      onSubmit: {})

    viewModel.submitAddress(
      dispatch: {
        runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
      },
      acceptedSubmissionSnapshot: { handle.navigationSnapshot })
    let firstAcceptedPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })

    viewModel.addressText = secondRawAddress
    text.value = secondRawAddress
    field.stringValue = secondRawAddress
    editor.string = secondRawAddress
    viewModel.submitAddress(
      dispatch: {
        runtime.actionDispatcher.dispatch($0, context: runtime.currentActionContext())
      },
      acceptedSubmissionSnapshot: { handle.navigationSnapshot })
    let secondSnapshot = handle.navigationSnapshot
    let secondAcceptedPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == pane.id })

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertEqual(field.stringValue, secondRawAddress)
    viewModel.update(
      request: PaneContentRenderRequest(
        workspaceTabID: tabID,
        paneContentID: firstAcceptedPane.id,
        displayIndex: firstAcceptedPane.displayIndex,
        title: firstAcceptedPane.effectiveTitle,
        kind: firstAcceptedPane.kind,
        paneContent: firstAcceptedPane,
        isKeyboardFocused: true),
      runtimeSnapshot: secondSnapshot,
      isAddressEditing: true)
    XCTAssertEqual(viewModel.addressText, secondRawAddress)
    XCTAssertEqual(viewModel.canonicalAddressRevision, 0)

    viewModel.update(
      request: PaneContentRenderRequest(
        workspaceTabID: tabID,
        paneContentID: secondAcceptedPane.id,
        displayIndex: secondAcceptedPane.displayIndex,
        title: secondAcceptedPane.effectiveTitle,
        kind: secondAcceptedPane.kind,
        paneContent: secondAcceptedPane,
        isKeyboardFocused: true),
      runtimeSnapshot: secondSnapshot,
      isAddressEditing: true)
    text.value = viewModel.addressText
    coordinator.applyCanonicalAddressRevision(viewModel.canonicalAddressRevision, to: field)

    let canonical = "https://duckduckgo.com/?q=browser%20runtime"
    XCTAssertEqual(viewModel.addressText, canonical)
    XCTAssertEqual(field.stringValue, canonical)
    XCTAssertEqual(editor.string, canonical)
    XCTAssertTrue(window.firstResponder === editor)
    coordinator.controlTextDidEndEditing(
      Notification(
        name: NSControl.textDidEndEditingNotification,
        object: field))
    XCTAssertEqual(text.value, canonical)
  }
}

@MainActor
private final class BrowserRequestedProfiles {
  private(set) var values: [BrowserProfileID] = []

  func append(_ profileID: BrowserProfileID) {
    values.append(profileID)
  }
}

@MainActor
private final class RepeatedNavigationPersistenceScheduler: SessionPersistenceScheduling {
  private(set) var scheduleCount = 0

  func schedule(
    after _: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork {
    scheduleCount += 1
    return RepeatedNavigationPersistenceWork()
  }
}

@MainActor
private final class RepeatedNavigationPersistenceWork: SessionPersistenceScheduledWork {
  func cancel() {}
}

@MainActor
private func targetedOpenURL(
  _ rawURL: String,
  pane: PaneContentRecord,
  runtime: IbudoRuntime
) -> ActionRequest {
  ActionRequest(
    id: "browser.open_url",
    payload: [
      "url": .string(rawURL),
      "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
      "pane_id": .string(pane.id.rawValue),
    ])
}

@MainActor
private func renderRequest(
  for pane: PaneContentRecord,
  in runtime: IbudoRuntime
) -> PaneContentRenderRequest {
  PaneContentRenderRequest(
    workspaceTabID: runtime.workspaceTabStore.selectedTabID,
    paneContentID: pane.id,
    displayIndex: pane.displayIndex,
    title: pane.effectiveTitle,
    kind: pane.kind,
    paneContent: pane,
    isKeyboardFocused: true)
}

private func firstBrowserNativeContainer(in view: NSView) -> BrowserNativeContainerView? {
  if let container = view as? BrowserNativeContainerView {
    return container
  }
  return view.subviews.lazy.compactMap(firstBrowserNativeContainer(in:)).first
}

private func firstBrowserAddressField(in view: NSView) -> BrowserAddressTextField? {
  if let field = view as? BrowserAddressTextField {
    return field
  }
  return view.subviews.lazy.compactMap(firstBrowserAddressField(in:)).first
}

@MainActor
private func waitForBrowserCondition(_ condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(1)
  while !condition(), Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
  return condition()
}

private final class BrowserAvailabilityObservations {
  private(set) var values: [Bool] = []

  func append(_ value: Bool) {
    values.append(value)
  }
}

@MainActor
private final class BrowserRenderRequestBox: ObservableObject {
  @Published var request: PaneContentRenderRequest

  init(_ request: PaneContentRenderRequest) {
    self.request = request
  }
}

@MainActor
private struct HostedBrowserRuntimePaneBridge: View {
  @ObservedObject var requestBox: BrowserRenderRequestBox
  let runtimeHandle: BrowserRuntimeHandle
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let canDispatch: (ActionRequest) -> Bool
  let navigationSnapshot: () -> BrowserRuntimeNavigationSnapshot?

  var body: some View {
    BrowserRuntimePaneBridge(
      request: requestBox.request,
      runtimeHandle: runtimeHandle,
      dispatch: dispatch,
      canDispatch: canDispatch,
      navigationSnapshot: navigationSnapshot)
  }
}
