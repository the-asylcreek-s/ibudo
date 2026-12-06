import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct BrowserActionSwiftPMTests {
  @Test
  func descriptorsRegisterBrowser03ActionFamily() throws {
    let registry = try ActionRegistry.builtIns(browserActions: Self.handlers())

    let openURL = try #require(registry.descriptor(for: "browser.open_url"))
    let browserActionIDs = registry.allDescriptors().map(\.id).filter {
      $0.rawValue.hasPrefix("browser.")
    }

    #expect(
      browserActionIDs == [
        "browser.open_url",
        "browser.back",
        "browser.forward",
        "browser.reload",
        "browser.copy_url",
        "browser.open_externally",
        "browser.focus_webview",
        "browser.focus_address_bar",
      ])
    #expect(openURL.title == "New Browser Pane")
    #expect(openURL.category == .browser)
    #expect(openURL.context == .workspaceTab)
    #expect(openURL.payloadSchema.fields["url"] == ActionPayloadField(.string, required: false))
    #expect(
      openURL.payloadSchema.fields["workspace_tab_id"]
        == ActionPayloadField(.string, required: false)
    )
    #expect(openURL.payloadSchema.fields["pane_id"] == ActionPayloadField(.string, required: false))
    #expect(
      openURL.payloadSchema.fields["profile_id"] == ActionPayloadField(.string, required: false)
    )
    #expect(openURL.sideEffects.contains(.mutatesSession))

    let expected: [(ActionID, String, ActionSideEffects)] = [
      ("browser.back", "Back", [.mutatesSession]),
      ("browser.forward", "Forward", [.mutatesSession]),
      ("browser.reload", "Reload", [.mutatesSession]),
      ("browser.copy_url", "Copy URL", [.mutatesExternalState]),
      ("browser.open_externally", "Open Externally", [.mutatesExternalState]),
      ("browser.focus_webview", "Focus WebView", []),
      ("browser.focus_address_bar", "Focus Address Bar", []),
    ]
    for (actionID, title, sideEffects) in expected {
      let descriptor = try #require(registry.descriptor(for: actionID))
      #expect(descriptor.title == title)
      #expect(descriptor.category == .browser)
      #expect(descriptor.context == .browserPane)
      #expect(
        descriptor.payloadSchema.fields == [
          "pane_id": ActionPayloadField(.string, required: false),
          "workspace_tab_id": ActionPayloadField(.string, required: false),
        ])
      #expect(descriptor.sideEffects == sideEffects)
      #expect(!descriptor.requiresConfirmation)
      #expect(descriptor.confirmationPrompt == nil)
    }
  }

  @Test
  func openURLWaitsThroughTheAsyncHandlerWhenOneIsGiven() async throws {
    let recorder = Recorder()
    let handlers = BrowserActionHandlers(
      openURL: { _, _ in .succeeded },
      openURLAsync: { request, _ in
        recorder.openURLRequests.append(request)
        return .unavailable(ActionUnavailable(reason: "No stream.", diagnosticCode: "session_unavailable"))
      })
    let registry = try ActionRegistry.builtIns(browserActions: handlers)
    let descriptor = try #require(registry.descriptor(for: "browser.open_url"))
    let asyncHandler = try #require(descriptor.asyncHandler)
    let request = ActionRequest(
      id: "browser.open_url", payload: ["url": .string("example.com"), "profile_id": .string("work")])

    let result = try await asyncHandler(request, ActionContextSnapshot(), .none) { $0() }

    #expect(
      result
        == .unavailable(ActionUnavailable(reason: "No stream.", diagnosticCode: "session_unavailable")))
    #expect(
      recorder.openURLRequests == [
        BrowserOpenURLActionRequest(
          actionID: "browser.open_url", rawURL: "example.com",
          profileID: try BrowserProfileID("work"))
      ])
    #expect(try ActionRegistry.builtIns(browserActions: Self.handlers()).descriptor(for: "browser.open_url")?.asyncHandler == nil)
  }

  @Test
  func paneActionsUseValidatedStableTargetsAndInjectedHandlers() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let request = ActionRequest(
      id: "browser.back",
      payload: [
        "workspace_tab_id": .string(" tab-1 "),
        "pane_id": .string(" pane-1 "),
      ]
    )
    let context = ActionContextSnapshot()

    #expect(handlers.paneActionAvailability(request, context) == .available)
    #expect(
      handlers.paneAction(request, context)
        == .succeeded(ActionDispatchReceipt(actionID: "browser.back")))
    #expect(
      recorder.paneAvailabilityRequests == [
        BrowserPaneActionRequest(
          actionID: "browser.back",
          workspaceTabID: "tab-1",
          paneID: "pane-1"
        )
      ])
    #expect(recorder.paneActionRequests == recorder.paneAvailabilityRequests)
  }

  @Test
  func paneActionsRejectInvalidTargetsAndUnknownBrowserActions() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = ActionContextSnapshot()
    let requests = [
      ActionRequest(id: "browser.back", payload: ["pane_id": .string(" ")]),
      ActionRequest(id: "browser.forward", payload: ["workspace_tab_id": .number(1)]),
      ActionRequest(id: "browser.open_url"),
      ActionRequest(id: "browser.unknown"),
    ]

    for request in requests {
      guard case .unavailable(let unavailable) = handlers.paneActionAvailability(request, context)
      else {
        Issue.record("Expected invalid pane action availability for \(request.id)")
        continue
      }
      #expect(unavailable.diagnosticCode == "invalid_browser_pane_action_payload")

      guard case .failed(let failure) = handlers.paneAction(request, context) else {
        Issue.record("Expected invalid pane action failure for \(request.id)")
        continue
      }
      #expect(failure.diagnostic.diagnosticCode == "invalid_browser_pane_action_payload")
    }
    #expect(recorder.paneAvailabilityRequests.isEmpty)
    #expect(recorder.paneActionRequests.isEmpty)
  }

  @Test
  func openURLUsesValidatedPayloadAndInjectedHandler() throws {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openURL(
      ActionRequest(
        id: "browser.open_url",
        payload: [
          "url": .string("example.com"),
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "profile_id": .string("default"),
        ]
      ),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    #expect(
      recorder.openURLRequests
        == [
          BrowserOpenURLActionRequest(
            actionID: "browser.open_url",
            rawURL: "example.com",
            workspaceTabID: "tab-1",
            paneID: "pane-1",
            profileID: .default
          )
        ]
    )
  }

  @Test
  func openURLCanCreateEmptyPaneWithoutURLPayload() throws {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let result = handlers.openURL(
      ActionRequest(id: "browser.open_url"),
      ActionContextSnapshot()
    )

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    #expect(
      recorder.openURLRequests
        == [
          BrowserOpenURLActionRequest(
            actionID: "browser.open_url",
            rawURL: nil
          )
        ]
    )
  }

  @Test
  func openURLRejectsInvalidPayloadBeforeCallingHandler() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let blankURL = handlers.openURL(
      ActionRequest(id: "browser.open_url", payload: ["url": .string(" ")]),
      ActionContextSnapshot()
    )
    let wrongType = handlers.openURL(
      ActionRequest(id: "browser.open_url", payload: ["url": .number(1)]),
      ActionContextSnapshot()
    )
    let blankProfile = handlers.openURL(
      ActionRequest(
        id: "browser.open_url",
        payload: ["url": .string("example.com"), "profile_id": .string(" ")]
      ),
      ActionContextSnapshot()
    )

    for result in [blankURL, wrongType, blankProfile] {
      guard case .failed(let failure) = result else {
        Issue.record("Expected invalid payload failure, got \(result)")
        continue
      }
      #expect(failure.diagnostic.domain == .browser)
      #expect(failure.diagnostic.diagnosticCode == "invalid_browser_open_url_payload")
    }
    #expect(recorder.openURLRequests.isEmpty)
  }

  @Test
  func openURLFailsOffMainThreadBeforeCallingHandler() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var offMainResult: ActionDispatchResult?

    Thread {
      offMainResult = handlers.openURL(
        ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
        ActionContextSnapshot()
      )
      semaphore.signal()
    }.start()

    semaphore.wait()

    guard case .failed(let failure) = offMainResult else {
      Issue.record("Expected off-main failure, got \(String(describing: offMainResult))")
      return
    }
    #expect(failure.diagnostic.domain == .browser)
    #expect(failure.diagnostic.diagnosticCode == "browser_off_main_thread")
    #expect(recorder.openURLRequests.isEmpty)
  }

  private static func handlers(
    recorder: Recorder = Recorder()
  ) -> BrowserActionHandlers {
    BrowserActionHandlers(
      openURL: { request, _ in
        recorder.openURLRequests.append(request)
        return .succeeded
      },
      paneActionAvailability: { request, _ in
        recorder.paneAvailabilityRequests.append(request)
        return .available
      },
      paneAction: { request, _ in
        recorder.paneActionRequests.append(request)
        return .succeeded
      }
    )
  }
}

@MainActor
private final class Recorder {
  var openURLRequests: [BrowserOpenURLActionRequest] = []
  nonisolated(unsafe) var paneAvailabilityRequests: [BrowserPaneActionRequest] = []
  var paneActionRequests: [BrowserPaneActionRequest] = []
}
