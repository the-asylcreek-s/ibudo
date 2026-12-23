import Foundation
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public static func tabTooltip(for paneContent: PaneContentRecord,
    profileDisplayName: (UUID) -> String? = { _ in nil }) -> String? {
    let lines: [String?]
    switch paneContent.kind {
    case .terminal:
      lines = [paneContent.terminalContext?.effectiveCWD ?? paneContent.effectiveTitle]
    case .sshTerminal:
      lines = [
        tabBadge(for: paneContent, profileDisplayName: profileDisplayName),
        paneContent.sshTerminalContext?.effectiveRemoteCWD?.path,
      ]
    case .filePreview:
      lines = [
        tabBadge(for: paneContent, profileDisplayName: profileDisplayName),
        paneContent.filePreviewContext?.location.path,
      ]
    case .browser:
      let browser = paneContent.browserContext
      lines = [
        paneContent.effectiveTitle,
        (browser?.currentURL ?? browser?.lastCommittedURL)?.absoluteString,
        tabBadge(for: paneContent, profileDisplayName: profileDisplayName)
          .map { "localhost in this pane opens on \($0)" },
      ]
    case .capturedPanel:
      lines = [paneContent.effectiveTitle]
    case .diff:
      return nil
    }
    let information = lines.compactMap { $0 }.filter { !$0.isEmpty }
    return information.isEmpty ? paneContent.effectiveTitle : information.joined(separator: "\n")
  }
}
