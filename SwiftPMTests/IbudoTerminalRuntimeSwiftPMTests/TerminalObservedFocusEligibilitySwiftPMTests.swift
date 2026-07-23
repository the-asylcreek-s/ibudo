import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalObservedFocusEligibilitySwiftPMTests {
  @Test func hiddenTerminalObservationCannotClaimRuntimeFocus() {
    let adapter = ObservedFocusTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-hidden")
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-hidden-terminal"
      ))
    var observations: [PaneContentID] = []
    registry.bindObservedFocusEligibility { _ in false }
    registry.bindObservedFocusHandler { observations.append($0) }

    adapter.emitObservedFocus(paneID)

    #expect(observations.isEmpty)
    #expect(registry.focusedPaneID == nil)
  }
}

@MainActor
private final class ObservedFocusTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalObservedFocusReportingAdapter
{
  var observedFocusHandler: TerminalObservedFocusHandler?

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for _: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason _: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }

  func emitObservedFocus(_ paneContentID: PaneContentID) {
    observedFocusHandler?(paneContentID, true)
  }
}
