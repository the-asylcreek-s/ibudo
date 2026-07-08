import Foundation
import IbudoCommands
import IbudoCore
import Testing

@MainActor
struct BrowserActionSwiftPMTests {
  @Test
  func descriptorsRegisterOnlyOpenURLForBrowser02() throws {
    let registry = try ActionRegistry.builtIns(browserActions: Self.handlers())

    let openURL = try #require(registry.descriptor(for: "browser.open_url"))
    let browserActionIDs = registry.allDescriptors().map(\.id).filter {
      $0.rawValue.hasPrefix("browser.")
    }

    #expect(browserActionIDs == ["browser.open_url"])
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
    BrowserActionHandlers { request, _ in
      recorder.openURLRequests.append(request)
      return .succeeded
    }
  }
}

@MainActor
private final class Recorder {
  var openURLRequests: [BrowserOpenURLActionRequest] = []
}
