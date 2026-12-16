import Foundation
import IbudoCore
import Testing

@Suite("ResolvedTerminalContextContractSwiftPMTests")
struct ResolvedTerminalContextContractSwiftPMTests {
  @Test
  func cwdSourceAndProviderStatusRawValuesMatchSpec() {
    #expect(TerminalContextCWDSource.nvimPlugin.rawValue == "nvim_plugin")
    #expect(TerminalContextCWDSource.tmuxActivePane.rawValue == "tmux_active_pane")
    #expect(TerminalContextCWDSource.shellReported.rawValue == "shell_reported")
    #expect(TerminalContextCWDSource.sshRemote.rawValue == "ssh_remote")
    #expect(TerminalContextCWDSource.requested.rawValue == "requested")
    #expect(TerminalContextCWDSource.none.rawValue == "none")
  }

  @Test
  func nvimOpenFileModesUseStablePluginRawValues() {
    #expect(NvimOpenFileMode.currentWindow.rawValue == "current_window")
    #expect(NvimOpenFileMode.verticalSplit.rawValue == "vertical_split")
    #expect(NvimOpenFileMode.horizontalSplit.rawValue == "horizontal_split")
  }

  @Test
  func snapshotCodableRoundTripsProviderDetails() throws {
    let resolvedAt = Date(timeIntervalSince1970: 1_782_000_000)
    let remoteCWD = RemoteLocation(
      authority: "prod-web",
      path: "/srv/app",
      trust: .reported
    )
    let snapshot = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      paneKind: .sshTerminal,
      resolvedAt: resolvedAt,
      localCWD: nil,
      remoteCWD: remoteCWD,
      providerGeneration: 7,
      cwdSource: .sshRemote,
      providerStatuses: [
        TerminalContextProviderStatusSnapshot(kind: .ssh, status: .available),
        TerminalContextProviderStatusSnapshot(kind: .shell, status: .notApplicable),
      ],
      toolContexts: [
        TerminalToolContextSnapshot(providerKind: .ssh, displayName: "prod-web")
      ],
      shell: ShellTerminalContextProviderSnapshot(status: .notApplicable),
      requestedCWD: RequestedCWDTerminalContextProviderSnapshot(
        status: .available,
        requestedCWD: "/Users/asyl/project"
      ),
      ssh: SSHTerminalContextProviderSnapshot(
        status: .available,
        remoteCWD: remoteCWD,
        toolContext: TerminalToolContextSnapshot(
          providerKind: .ssh,
          displayName: "prod-web",
          displayDetails: ["trusted remote cwd"]
        ),
        capabilities: [.reportRemoteCWD, .describeRemoteLocation]
      ),
      capabilities: [.reportRemoteCWD],
      unavailableReasons: [.providerNotRegistered]
    )

    let data = try JSONEncoder().encode(snapshot)
    let decoded = try JSONDecoder().decode(ResolvedTerminalContextSnapshot.self, from: data)

    #expect(decoded == snapshot)
    #expect(decoded.localCWD == nil)
    #expect(decoded.remoteCWD == remoteCWD)
    #expect(decoded.providerGeneration == 7)
    #expect(decoded.ssh.remoteCWD == remoteCWD)
    #expect(decoded.toolContexts.count == 1)
    #expect(decoded.toolContexts.first?.providerKind == .ssh)
    #expect(decoded.cwdSource == .sshRemote)
  }

  @Test
  func snapshotDecodesOmittedOptionalFieldsWithDefaults() throws {
    let data = """
      {
        "workspaceID": "workspace-1",
        "workspaceTabID": "tab-1",
        "paneContentID": "pane-1",
        "paneKind": "terminal",
        "resolvedAt": 1782000000,
        "cwdSource": "none"
      }
      """.data(using: .utf8)!

    let snapshot = try JSONDecoder().decode(ResolvedTerminalContextSnapshot.self, from: data)

    #expect(snapshot.workspaceID == "workspace-1")
    #expect(snapshot.workspaceTabID == "tab-1")
    #expect(snapshot.paneContentID == "pane-1")
    #expect(snapshot.paneKind == .terminal)
    #expect(snapshot.localCWD == nil)
    #expect(snapshot.remoteCWD == nil)
    #expect(snapshot.providerGeneration == nil)
    #expect(snapshot.providerStatuses.isEmpty)
    #expect(snapshot.toolContexts.isEmpty)
    #expect(snapshot.shell.status == .notRegistered)
    #expect(snapshot.requestedCWD.status == .notRegistered)
    #expect(snapshot.ssh.status == .notRegistered)
    #expect(snapshot.capabilities.isEmpty)
    #expect(snapshot.unavailableReasons.isEmpty)
  }

  @Test
  func providerDetailsCapStringsAndCollections() {
    let longValue = String(repeating: "x", count: 400)
    let toolContext = TerminalToolContextSnapshot(
      providerKind: .nvimPlugin,
      displayName: longValue,
      displayDetails: Array(repeating: longValue, count: 40)
    )
    let provider = ShellTerminalContextProviderSnapshot(
      status: .available,
      toolContext: toolContext,
      capabilities: Array(repeating: .reportLocalCWD, count: 40),
      unavailableReasons: Array(repeating: .providerUnavailable, count: 40)
    )

    #expect(provider.toolContext?.displayName?.count == TerminalToolContextSnapshot.maxStringLength)
    #expect(provider.toolContext?.displayDetails.count == TerminalToolContextSnapshot.maxListCount)
    #expect(
      provider.toolContext?.displayDetails.first?.count
        == TerminalToolContextSnapshot.maxStringLength)
    #expect(provider.capabilities.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(provider.unavailableReasons.count == TerminalContextProviderDetailLimits.maxListCount)
  }

  @Test
  func functionalCWDAndPathFieldsArePreservedAtConstructionAndDecoding() throws {
    let longValue =
      "/Users/asyl/"
      + Array(repeating: "long-path-component", count: 30)
      .joined(separator: "/")
    let shell = ShellTerminalContextProviderSnapshot(status: .available, reportedCWD: longValue)
    let requested = RequestedCWDTerminalContextProviderSnapshot(
      status: .available,
      requestedCWD: longValue
    )
    let ssh = SSHTerminalContextProviderSnapshot(
      status: .available,
      remoteCWD: RemoteLocation(authority: "prod-web", path: longValue, trust: .reported)
    )

    #expect(shell.reportedCWD == longValue)
    #expect(requested.requestedCWD == longValue)
    #expect(ssh.remoteCWD?.path == longValue)

    let data = """
      {
        "status": "available",
        "remoteCWD": {
          "authority": "prod-web",
          "path": "\(longValue)",
          "trust": "reported"
        }
      }
      """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(SSHTerminalContextProviderSnapshot.self, from: data)

    #expect(decoded.remoteCWD?.path == longValue)
  }

  @Test
  func sshRemoteCWDStaysSeparateFromLocalCWD() {
    let remoteCWD = RemoteLocation(
      authority: "prod-web",
      path: "/srv/app",
      trust: .reported
    )
    let snapshot = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: "pane-1",
      paneKind: .sshTerminal,
      resolvedAt: Date(timeIntervalSince1970: 1_782_000_000),
      localCWD: nil,
      remoteCWD: remoteCWD,
      cwdSource: .sshRemote,
      ssh: SSHTerminalContextProviderSnapshot(status: .available, remoteCWD: remoteCWD)
    )

    #expect(snapshot.localCWD == nil)
    #expect(snapshot.remoteCWD?.path == "/srv/app")
    #expect(snapshot.ssh.remoteCWD?.path == "/srv/app")
  }

  @Test
  func existingTerminalPaneContextBehaviorIsUnchanged() {
    let terminal = TerminalPaneContext(
      requestedCWD: "/requested",
      reportedCWD: "/reported"
    )
    let ssh = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
      requestedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/requested",
        trust: .requested
      ),
      reportedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/reported",
        trust: .reported
      )
    )

    #expect(terminal.effectiveCWD == "/reported")
    #expect(ssh.effectiveRemoteCWD?.path == "/reported")
    #expect(ssh.effectiveRemoteCWD?.trust == .reported)
  }

  @Test
  func nvimTrustedFilePolicyAcceptsCWDWorkspaceCurrentFileAndBuffers() {
    let policy = NvimTrustedFilePolicy(
      registeredCWD: "/Users/asyl/project",
      acceptedWorkspaceRoots: ["/Users/asyl/workspace"],
      currentFilePath: "/Users/asyl/current/File.swift",
      bufferFilePaths: [
        "/Users/asyl/buffer/One.swift",
        "/Users/asyl/buffer/Two.swift",
      ]
    )

    #expect(policy.accepts("/Users/asyl/project/Sources/App.swift"))
    #expect(policy.accepts("/Users/asyl/workspace/Package.swift"))
    #expect(policy.accepts("/Users/asyl/current/File.swift"))
    #expect(policy.accepts("/Users/asyl/buffer/Two.swift"))
  }

  @Test
  func nvimTrustedFilePolicyAcceptsMacOSPrivatePathAliases() {
    let policy = NvimTrustedFilePolicy(
      registeredCWD: "/private/tmp", currentFilePath: "/private/etc/hosts")

    #expect(policy.registeredCWD == "/tmp")
    #expect(policy.currentFilePath == "/etc/hosts")
    #expect(policy.accepts("/private/tmp"))
    #expect(policy.accepts("/etc/hosts"))
    #expect(!policy.accepts("/private/tmp/../etc/passwd"))
  }

  @Test
  func nvimTrustedFilePolicyRejectsUnsafeAndOutOfContextPaths() {
    let policy = NvimTrustedFilePolicy(
      registeredCWD: "/Users/asyl/project",
      acceptedWorkspaceRoots: ["/Users/asyl/workspace"],
      currentFilePath: "/Users/asyl/current/File.swift",
      bufferFilePaths: ["/Users/asyl/buffer/One.swift"]
    )

    #expect(!policy.accepts(""))
    #expect(!policy.accepts("Sources/App.swift"))
    #expect(!policy.accepts("file:///Users/asyl/project/Sources/App.swift"))
    #expect(!policy.accepts("ssh://host/Users/asyl/project/Sources/App.swift"))
    #expect(!policy.accepts("/Users/asyl/project/../secret.swift"))
    #expect(!policy.accepts("/Users/asyl/project\u{0}/Sources/App.swift"))
    #expect(!policy.accepts("/Users/asyl/project-other/Sources/App.swift"))
    #expect(!policy.accepts("/Users/asyl/outside/File.swift"))
  }

  @Test
  func nvimTrustedFilePolicyDoesNotAuthorizeTruncatedPathInputs() {
    let truncatedPath =
      "/Users/asyl/"
      + String(
        repeating: "a",
        count: TerminalContextProviderDetailLimits.maxStringLength - "/Users/asyl/".count
      )
    let overlongActualPath = truncatedPath + "/actual"
    let policy = NvimTrustedFilePolicy(
      registeredCWD: nil,
      acceptedWorkspaceRoots: [overlongActualPath],
      currentFilePath: overlongActualPath,
      bufferFilePaths: [overlongActualPath]
    )

    #expect(!policy.accepts(truncatedPath))
    #expect(!policy.accepts(truncatedPath + "/File.swift"))
  }
}
