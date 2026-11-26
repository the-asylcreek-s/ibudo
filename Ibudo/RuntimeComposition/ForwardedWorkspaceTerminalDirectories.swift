import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
extension ForwardedWorkspaceGraph {
  func ownerReportedDirectory(_ report: String) -> String? {
    let host: String?
    let path: String
    let verbatimPrefix = "kitty-shell-cwd://"
    if report.hasPrefix(verbatimPrefix) {
      // This scheme carries the path verbatim; URL parsing would cut it at "#" or "?".
      let rest = report.dropFirst(verbatimPrefix.count)
      guard let slash = rest.firstIndex(of: "/") else { return nil }
      host = String(rest[..<slash])
      path = String(rest[slash...])
    } else {
      guard let uri = URLComponents(string: report), uri.scheme == "file" else { return nil }
      host = uri.host
      path = uri.path
    }
    guard let host = host?.lowercased(),
      host == "localhost" || host == handshake.info.hostname.lowercased(),
      path.hasPrefix("/"), !path.utf8.contains(0)
    else { return nil }
    return path
  }

  func ownerDirectory(for pane: PaneContentRecord) -> (path: String?, source: TerminalContextCWDSource)? {
    guard pane.kind == .terminal, let stored = pane.terminalContext else { return nil }
    let reported = stored.reportedCWD
    let cwd = [reported, stored.requestedCWD, handshake.info.home].compactMap { $0 }
      .first { $0.hasPrefix("/") && !$0.utf8.contains(0) }
    return (cwd, cwd == reported ? .shellReported : .requested)
  }
}
