import Foundation
import IbudoCore
import Testing

@Suite("ToolPaneNavigationSwiftPMTests")
struct ToolPaneNavigationSwiftPMTests {
  @Test
  func directionsUseStableRawValues() {
    #expect(ToolPaneNavigationDirection.left.rawValue == "left")
    #expect(ToolPaneNavigationDirection.right.rawValue == "right")
    #expect(ToolPaneNavigationDirection.up.rawValue == "up")
    #expect(ToolPaneNavigationDirection.down.rawValue == "down")
  }

  @Test
  func resultStatusesDistinguishNavigationOutcomes() {
    #expect(ToolPaneNavigationResult.handledMovement.rawValue == "handled_movement")
    #expect(ToolPaneNavigationResult.toolEdge.rawValue == "tool_edge")
    #expect(ToolPaneNavigationResult.outerEdge.rawValue == "outer_edge")
    #expect(ToolPaneNavigationResult.unavailableHelper.rawValue == "unavailable_helper")
    #expect(ToolPaneNavigationResult.unavailableEndpoint.rawValue == "unavailable_endpoint")
    #expect(ToolPaneNavigationResult.staleRequest.rawValue == "stale_request")
    #expect(ToolPaneNavigationResult.sourceMismatch.rawValue == "source_mismatch")
    #expect(ToolPaneNavigationResult.failedToolAction.rawValue == "failed_tool_action")
  }

  @Test
  func diagnosticCasesUseStableRawValues() {
    #expect(ToolPaneNavigationDiagnosticCase.handledIbudoPane.rawValue == "navigation.handled.ibudo_pane")
    #expect(ToolPaneNavigationDiagnosticCase.handledTmuxPane.rawValue == "navigation.handled.tmux_pane")
    #expect(ToolPaneNavigationDiagnosticCase.handledNvimSplit.rawValue == "navigation.handled.nvim_split")
    #expect(ToolPaneNavigationDiagnosticCase.unhandledOuterEdge.rawValue == "navigation.unhandled.outer_edge")
    #expect(ToolPaneNavigationDiagnosticCase.unhandledSurfaceEdge.rawValue == "navigation.unhandled.surface_edge")
    #expect(ToolPaneNavigationDiagnosticCase.rejectedStaleRequest.rawValue == "navigation.rejected.stale_request")
    #expect(ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue == "navigation.rejected.source_mismatch")
    #expect(ToolPaneNavigationDiagnosticCase.unavailableHelper.rawValue == "navigation.unavailable.helper")
    #expect(ToolPaneNavigationDiagnosticCase.unavailableEndpoint.rawValue == "navigation.unavailable.endpoint")
    #expect(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue == "navigation.failed.tmux_command")
    #expect(ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue == "navigation.failed.nvim_rpc")
  }

  @Test
  func navigationContractsRoundTripThroughCodable() throws {
    let encoded = try JSONEncoder().encode(ToolPaneNavigationDiagnosticCase.failedNvimRPC)
    let decoded = try JSONDecoder().decode(ToolPaneNavigationDiagnosticCase.self, from: encoded)

    #expect(decoded == .failedNvimRPC)
  }

  @Test
  func nvimNavigationCapabilitiesExtendOpenFileCapabilities() {
    #expect(NvimTerminalContextCapability.openFileInCurrentWindow.rawValue == "open_file_current_window")
    #expect(NvimTerminalContextCapability.openFileInVerticalSplit.rawValue == "open_file_vertical_split")
    #expect(NvimTerminalContextCapability.openFileInHorizontalSplit.rawValue == "open_file_horizontal_split")
    #expect(NvimTerminalContextCapability.tryMove.rawValue == "tool.nvim.try_move")
    #expect(NvimTerminalContextCapability.focusEdge.rawValue == "tool.nvim.focus_edge")
  }
}
