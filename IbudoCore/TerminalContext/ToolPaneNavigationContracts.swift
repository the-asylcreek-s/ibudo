import Foundation

public enum ToolPaneNavigationDirection: String, Sendable, Codable, Equatable {
  case left
  case right
  case up
  case down
}

public enum ToolPaneNavigationResult: String, Sendable, Codable, Equatable {
  case handledMovement = "handled_movement"
  case toolEdge = "tool_edge"
  case outerEdge = "outer_edge"
  case unavailableHelper = "unavailable_helper"
  case unavailableEndpoint = "unavailable_endpoint"
  case staleRequest = "stale_request"
  case sourceMismatch = "source_mismatch"
  case failedToolAction = "failed_tool_action"
}

public enum ToolPaneNavigationDiagnosticCase: String, Sendable, Codable, Equatable {
  case handledIbudoPane = "navigation.handled.ibudo_pane"
  case handledTmuxPane = "navigation.handled.tmux_pane"
  case handledNvimSplit = "navigation.handled.nvim_split"
  case unhandledOuterEdge = "navigation.unhandled.outer_edge"
  case unhandledSurfaceEdge = "navigation.unhandled.surface_edge"
  case rejectedStaleRequest = "navigation.rejected.stale_request"
  case rejectedSourceMismatch = "navigation.rejected.source_mismatch"
  case unavailableHelper = "navigation.unavailable.helper"
  case unavailableEndpoint = "navigation.unavailable.endpoint"
  case failedTmuxCommand = "navigation.failed.tmux_command"
  case failedNvimRPC = "navigation.failed.nvim_rpc"
}
