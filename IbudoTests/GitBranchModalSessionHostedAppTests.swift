import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitBranchModalSheetHostedAppTests: XCTestCase {
  func testSheetAcceptsSeparatedCancelClick() async throws {
    _ = NSApplication.shared
    let backgroundWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    backgroundWindow.makeKeyAndOrderFront(nil)
    let probe = ModalEventProbe()
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { _ in }
    )
    let postBackgroundClick = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard
          let sheet = coordinator.windowForTesting,
          sheet.isVisible
        else {
          probe.presentationWasMissing = true
          coordinator.cancelForTesting()
          return
        }
        probe.presentationWasSheet = backgroundWindow.attachedSheet === sheet
        probe.hadApplicationModalWindow = NSApp.modalWindow != nil
      }
    }
    let postCancelDown = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard
          let sheet = coordinator.windowForTesting,
          let cancelButton = coordinator.cancelButtonForTesting
        else { return }
        postMouseEvent(.leftMouseDown, to: cancelButton, in: sheet)
      }
    }
    let postCancelUp = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard
          let sheet = coordinator.windowForTesting,
          let cancelButton = coordinator.cancelButtonForTesting
        else { return }
        postMouseEvent(.leftMouseUp, to: cancelButton, in: sheet)
      }
    }
    let cancelOnTimeout = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard coordinator.windowForTesting?.isVisible == true else { return }
        probe.timedOut = true
        coordinator.cancelForTesting()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: postBackgroundClick)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: postCancelDown)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: postCancelUp)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: cancelOnTimeout)
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"),
            currentFullRefName: "refs/heads/main",
            proposedName: "main"
          ),
          context: ActionContextSnapshot(focusedWindowID: "main-window"),
          origin: .panel
        ),
        parentWindow: backgroundWindow
      )
    }

    let outcome = await task.value
    postBackgroundClick.cancel()
    postCancelDown.cancel()
    postCancelUp.cancel()
    cancelOnTimeout.cancel()
    XCTAssertEqual(outcome, .cancelled)
    XCTAssertFalse(probe.presentationWasMissing)
    XCTAssertTrue(probe.presentationWasSheet)
    XCTAssertFalse(probe.hadApplicationModalWindow)
    XCTAssertFalse(probe.timedOut)
    XCTAssertFalse(coordinator.windowForTesting?.isVisible == true)
    backgroundWindow.orderOut(nil)
    HostedAppKitFixtureLifetimePool.retain(backgroundWindow)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }
}

@MainActor
private final class ModalEventProbe {
  var presentationWasMissing = false
  var presentationWasSheet = false
  var hadApplicationModalWindow = false
  var timedOut = false
}

@MainActor
private func postMouseEvent(
  _ type: NSEvent.EventType,
  to button: NSButton,
  in window: NSWindow
) {
  let location = button.convert(
    NSPoint(x: button.bounds.midX, y: button.bounds.midY),
    to: nil
  )
  if let event = NSEvent.mouseEvent(
    with: type,
    location: location,
    modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: window.windowNumber,
    context: nil,
    eventNumber: 1,
    clickCount: 1,
    pressure: 1
  ) {
    window.sendEvent(event)
  }
}
