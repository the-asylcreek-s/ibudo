import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public static func tabTooltip(for paneContent: PaneContentRecord) -> String? {
    let lines: [String?]
    switch paneContent.kind {
    case .terminal:
      lines = [paneContent.terminalContext?.effectiveCWD ?? paneContent.effectiveTitle]
    case .sshTerminal:
      lines = [
        paneContent.sshTerminalContext?.resolvedDisplayLabel,
        paneContent.sshTerminalContext?.effectiveRemoteCWD?.path,
      ]
    case .filePreview:
      lines = [
        paneContent.filePreviewContext?.location.remote?.sourceLabel,
        paneContent.filePreviewContext?.location.path,
      ]
    case .browser:
      let browser = paneContent.browserContext
      lines = [
        paneContent.effectiveTitle,
        (browser?.currentURL ?? browser?.lastCommittedURL)?.absoluteString,
      ]
    case .capturedPanel:
      lines = [paneContent.effectiveTitle]
    case .changes:
      return nil
    }
    let information = lines.compactMap { $0 }.filter { !$0.isEmpty }
    return information.isEmpty ? paneContent.effectiveTitle : information.joined(separator: "\n")
  }
}
