import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitBranchModalSessionHostedAppTests: XCTestCase {
  func testModalSessionBlocksBackgroundClickAndDispatchesCancelClick() async throws {
    _ = NSApplication.shared
    let backgroundWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    let backgroundButton = NSButton(title: "Background", target: nil, action: nil)
    backgroundButton.frame = NSRect(x: 20, y: 20, width: 120, height: 32)
    var backgroundActivationCount = 0
    let backgroundTarget = BlockActionTarget {
      backgroundActivationCount += 1
    }
    backgroundButton.target = backgroundTarget
    backgroundButton.action = #selector(BlockActionTarget.invoke)
    backgroundWindow.contentView?.addSubview(backgroundButton)
    backgroundWindow.makeKeyAndOrderFront(nil)
    let probe = ModalEventProbe()
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { _ in }
    )
    let postEvents = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard
          let modalWindow = coordinator.windowForTesting,
          let cancelButton = coordinator.cancelButtonForTesting,
          modalWindow.isVisible
        else {
          probe.presentationWasMissing = true
          coordinator.cancelForTesting()
          return
        }
        postClick(to: backgroundButton, in: backgroundWindow)
        postClick(to: cancelButton, in: modalWindow)
      }
    }
    let cancelOnTimeout = DispatchWorkItem {
      MainActor.assumeIsolated {
        guard coordinator.windowForTesting?.isVisible == true else { return }
        probe.timedOut = true
        coordinator.cancelForTesting()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: postEvents)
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
        )
      )
    }

    let outcome = await task.value
    postEvents.cancel()
    cancelOnTimeout.cancel()
    XCTAssertEqual(outcome, .cancelled)
    XCTAssertFalse(probe.presentationWasMissing)
    XCTAssertFalse(probe.timedOut)
    XCTAssertFalse(coordinator.windowForTesting?.isVisible == true)
    XCTAssertEqual(backgroundActivationCount, 0)
    backgroundWindow.close()
    withExtendedLifetime((coordinator, backgroundTarget)) {}
  }
}

@MainActor
private final class ModalEventProbe {
  var presentationWasMissing = false
  var timedOut = false
}

@MainActor
private final class BlockActionTarget: NSObject {
  private let action: () -> Void

  init(action: @escaping () -> Void) {
    self.action = action
  }

  @objc func invoke() {
    action()
  }
}

@MainActor
private func postClick(to button: NSButton, in window: NSWindow) {
  let location = button.convert(
    NSPoint(x: button.bounds.midX, y: button.bounds.midY),
    to: nil
  )
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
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
      NSApp.postEvent(event, atStart: false)
    }
  }
}
