import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
extension ForwardedWorkspaceGraph {
  func ownerDirectory(for pane: PaneContentRecord) -> (path: String?, source: TerminalContextCWDSource)? {
    guard pane.kind == .terminal, let stored = pane.terminalContext else { return nil }
    let reported = stored.reportedCWD
    let cwd = [reported, stored.requestedCWD, handshake.info.home].compactMap { $0 }
      .first { $0.hasPrefix("/") && !$0.utf8.contains(0) }
    return (cwd, cwd == reported ? .shellReported : .requested)
  }
}
