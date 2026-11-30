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

    #expect(TerminalContextProviderStatus.available.rawValue == "available")
    #expect(TerminalContextProviderStatus.unavailable.rawValue == "unavailable")
    #expect(TerminalContextProviderStatus.stale.rawValue == "stale")
    #expect(TerminalContextProviderStatus.invalid.rawValue == "invalid")
    #expect(TerminalContextProviderStatus.notRegistered.rawValue == "not_registered")
    #expect(TerminalContextProviderStatus.notApplicable.rawValue == "not_applicable")
  }

  @Test
  func providerKindRawValuesMatchSpec() {
    #expect(TerminalContextProviderKind.shell.rawValue == "shell")
    #expect(TerminalContextProviderKind.requestedCWD.rawValue == "requested")
    #expect(TerminalContextProviderKind.ssh.rawValue == "ssh")
    #expect(TerminalContextProviderKind.tmux.rawValue == "tmux")
    #expect(TerminalContextProviderKind.nvimPlugin.rawValue == "nvim")
  }

  @Test
  func unavailableReasonRawValuesMatchSpec() {
    #expect(TerminalContextUnavailableReason.providerUnavailable.rawValue == "provider_unavailable")
    #expect(
      TerminalContextUnavailableReason.providerNotRegistered.rawValue == "provider_not_registered")
    #expect(
      TerminalContextUnavailableReason.providerNotApplicable.rawValue == "provider_not_applicable")
    #expect(TerminalContextUnavailableReason.staleContext.rawValue == "stale_context")
    #expect(TerminalContextUnavailableReason.invalidContext.rawValue == "invalid_context")
    #expect(
      TerminalContextUnavailableReason.unsupportedPaneKind.rawValue == "unsupported_pane_kind")
    #expect(TerminalContextUnavailableReason.noReportedCWD.rawValue == "no_reported_cwd")
    #expect(TerminalContextUnavailableReason.noRemoteCWD.rawValue == "remote_cwd_unavailable")

    #expect(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue == "nvim_instance_missing")
    #expect(NvimTerminalContextDiagnosticCode.instanceStale.rawValue == "nvim_instance_stale")
    #expect(
      NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
        == "nvim_path_outside_trusted_context"
    )
    #expect(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue == "nvim_rpc_unavailable")
    #expect(NvimTerminalContextDiagnosticCode.rpcRejected.rawValue == "nvim_rpc_rejected")
  }

  @Test
  func tmuxSnapshotDecodesLegacyMinimalPayloadWithNewDefaults() throws {
    let data = """
      {
        "status": "available",
        "activePaneID": "%3",
        "activePaneCWD": "/Users/asyl/project"
      }
      """.data(using: .utf8)!

    let snapshot = try JSONDecoder().decode(TmuxTerminalContextProviderSnapshot.self, from: data)

    #expect(snapshot.status == .available)
    #expect(snapshot.activePaneID == "%3")
    #expect(snapshot.activePaneCWD == "/Users/asyl/project")
    #expect(snapshot.socketPath == nil)
    #expect(snapshot.socketName == nil)
    #expect(snapshot.serverPID == nil)
    #expect(snapshot.activeSessionID == nil)
    #expect(snapshot.activeWindowID == nil)
    #expect(snapshot.selectableSessions.isEmpty)
    #expect(snapshot.selectableWindows.isEmpty)
    #expect(snapshot.selectablePanes.isEmpty)
    #expect(snapshot.clientIdentity == nil)
    #expect(snapshot.lastSeenAt == nil)
    #expect(snapshot.staleAfter == nil)
    #expect(snapshot.tmuxCapabilities.isEmpty)
  }

  @Test
  func tmuxSnapshotRoundTripsPositiveServerPIDAndNormalizesNonpositiveValues() throws {
    let snapshot = TmuxTerminalContextProviderSnapshot(
      status: .available,
      serverPID: 12_345
    )

    let roundTripped = try JSONDecoder().decode(
      TmuxTerminalContextProviderSnapshot.self,
      from: JSONEncoder().encode(snapshot)
    )

    #expect(roundTripped.serverPID == 12_345)
    #expect(TmuxTerminalContextProviderSnapshot(serverPID: 0).serverPID == nil)
    #expect(TmuxTerminalContextProviderSnapshot(serverPID: -1).serverPID == nil)

    let nonpositiveData = """
      {
        "status": "available",
        "serverPID": -1
      }
      """.data(using: .utf8)!
    let decodedNonpositive = try JSONDecoder().decode(
      TmuxTerminalContextProviderSnapshot.self,
      from: nonpositiveData
    )
    #expect(decodedNonpositive.serverPID == nil)
  }

  @Test
  func tmuxSnapshotServerPIDIsReadOnlyAfterNormalization() {
    let keyPath: KeyPath<TmuxTerminalContextProviderSnapshot, Int?> = \.serverPID

    #expect(
      !(keyPath is WritableKeyPath<TmuxTerminalContextProviderSnapshot, Int?>)
    )
  }

  @Test
  func nvimOpenFileModesUseStablePluginRawValues() {
    #expect(NvimOpenFileMode.currentWindow.rawValue == "current_window")
    #expect(NvimOpenFileMode.verticalSplit.rawValue == "vertical_split")
    #expect(NvimOpenFileMode.horizontalSplit.rawValue == "horizontal_split")
  }

  @Test
  func nvimSurfaceIdentityDefaultsLocalAndRoundTripsNestedSnapshot() throws {
    let legacyData = """
      {
        "status": "available",
        "workingDirectory": "/Users/asyl/project"
      }
      """.data(using: .utf8)!

    let legacy = try JSONDecoder().decode(
      NvimTerminalContextProviderSnapshot.self,
      from: legacyData
    )
    #expect(legacy.surfaceIdentity == .local)

    let identity = NvimTerminalSurfaceIdentity.tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: "/private/tmp/tmux-501/default",
        serverPID: 12_345,
        tmuxPaneID: "%7"
      )
    )
    let snapshot = NvimTerminalContextProviderSnapshot(
      status: .available,
      instanceID: "nvim-1",
      surfaceIdentity: identity
    )

    let data = try JSONEncoder().encode(snapshot)
    let decoded = try JSONDecoder().decode(NvimTerminalContextProviderSnapshot.self, from: data)

    #expect(decoded.surfaceIdentity == identity)
    #expect(decoded == snapshot)
  }

  @Test
  func nvimTmuxSurfaceIdentityBoundsDurableStringFields() {
    let longValue = String(repeating: "x", count: 400)
    let identity = NvimTmuxTerminalSurfaceIdentity(
      socketPath: "/" + longValue,
      serverPID: 12_345,
      tmuxPaneID: "%" + longValue
    )

    #expect(identity.socketPath.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(identity.tmuxPaneID.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(identity.serverPID == 12_345)
  }

  @Test
  func nvimTmuxSurfaceIdentityDecodingCannotBypassBounds() throws {
    let longValue = String(repeating: "x", count: 400)
    let data = """
      {
        "socketPath": "/\(longValue)",
        "serverPID": 12345,
        "tmuxPaneID": "%\(longValue)"
      }
      """.data(using: .utf8)!

    let identity = try JSONDecoder().decode(NvimTmuxTerminalSurfaceIdentity.self, from: data)

    #expect(identity.socketPath.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(identity.tmuxPaneID.count == TerminalContextProviderDetailLimits.maxStringLength)
  }

  @Test
  func nvimSnapshotCodableDefaultsAndAliasesStaySourceCompatible() throws {
    let legacyData = """
      {
        "status": "available",
        "focusedFilePath": "/Users/asyl/project/Sources/App.swift",
        "workingDirectory": "/Users/asyl/project"
      }
      """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(
      NvimTerminalContextProviderSnapshot.self, from: legacyData)

    #expect(decoded.status == .available)
    #expect(decoded.currentFilePath == "/Users/asyl/project/Sources/App.swift")
    #expect(decoded.focusedFilePath == "/Users/asyl/project/Sources/App.swift")
    #expect(decoded.workingDirectory == "/Users/asyl/project")
    #expect(decoded.instanceID == nil)
    #expect(decoded.bufferFilePaths.isEmpty)
    #expect(decoded.rpcAddress == nil)
    #expect(decoded.supportedOpenModes.isEmpty)
    #expect(decoded.nvimCapabilities.isEmpty)
    #expect(decoded.lastSeenAt == nil)
    #expect(decoded.staleAfter == nil)
    #expect(decoded.surfaceIdentity == .local)
  }

  @Test
  func nvimMovementCapabilityRawValuesAreUnsupported() {
    #expect(NvimTerminalContextCapability(rawValue: "tool.nvim.try_move") == nil)
    #expect(NvimTerminalContextCapability(rawValue: "tool.nvim.focus_edge") == nil)
  }

  @Test
  func nvimSnapshotRejectsMovementCapabilities() throws {
    let data = """
      {
        "status": "available",
        "nvimCapabilities": [
          "open_file_current_window",
          "tool.nvim.try_move",
          "tool.nvim.focus_edge"
        ]
      }
      """.data(using: .utf8)!

    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(NvimTerminalContextProviderSnapshot.self, from: data)
    }
  }

  @Test
  func nvimSnapshotStoresBoundedProviderDetails() throws {
    let longValue =
      "/Users/asyl/"
      + Array(repeating: "long-path-component", count: 30)
      .joined(separator: "/")
    let snapshot = NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: longValue,
      instanceID: String(repeating: "i", count: 400),
      currentFilePath: longValue,
      bufferFilePaths: Array(repeating: longValue, count: 40),
      rpcAddress: String(repeating: "r", count: 400),
      supportedOpenModes: Array(repeating: .verticalSplit, count: 40),
      nvimCapabilities: Array(repeating: .openFileInVerticalSplit, count: 40)
    )

    #expect(snapshot.instanceID?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.currentFilePath?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.focusedFilePath == snapshot.currentFilePath)
    #expect(snapshot.workingDirectory?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.bufferFilePaths.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(
      snapshot.bufferFilePaths.first?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.rpcAddress?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(snapshot.supportedOpenModes.count == TerminalContextProviderDetailLimits.maxListCount)
    #expect(snapshot.nvimCapabilities.count == TerminalContextProviderDetailLimits.maxListCount)
  }

  @Test
  func nvimFocusedFilePathRemainsMutableSourceCompatibleAlias() {
    var snapshot = NvimTerminalContextProviderSnapshot()

    snapshot.focusedFilePath = "/Users/asyl/project/Sources/App.swift"

    #expect(snapshot.focusedFilePath == "/Users/asyl/project/Sources/App.swift")
    #expect(snapshot.currentFilePath == "/Users/asyl/project/Sources/App.swift")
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
      tmux: TmuxTerminalContextProviderSnapshot(status: .notRegistered),
      nvim: NvimTerminalContextProviderSnapshot(status: .notRegistered),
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
    #expect(snapshot.tmux.status == .notRegistered)
    #expect(snapshot.nvim.status == .notRegistered)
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
    let provider = NvimTerminalContextProviderSnapshot(
      status: .available,
      toolContext: toolContext,
      capabilities: Array(repeating: .reportFocusedFile, count: 40),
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
    let tmux = TmuxTerminalContextProviderSnapshot(
      status: .available,
      activePaneCWD: longValue
    )
    let nvim = NvimTerminalContextProviderSnapshot(
      status: .available,
      focusedFilePath: longValue,
      workingDirectory: longValue
    )

    #expect(shell.reportedCWD == longValue)
    #expect(requested.requestedCWD == longValue)
    #expect(ssh.remoteCWD?.path == longValue)
    #expect(tmux.activePaneCWD == longValue)
    #expect(nvim.focusedFilePath?.count == TerminalContextProviderDetailLimits.maxStringLength)
    #expect(nvim.workingDirectory?.count == TerminalContextProviderDetailLimits.maxStringLength)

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

    let tmuxData = """
      {
        "status": "available",
        "activePaneCWD": "\(longValue)"
      }
      """.data(using: .utf8)!

    let decodedTmux = try JSONDecoder().decode(
      TmuxTerminalContextProviderSnapshot.self, from: tmuxData)

    #expect(decodedTmux.activePaneCWD == longValue)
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
