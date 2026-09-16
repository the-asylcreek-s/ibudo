import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteHelperBootstrapDiagnosticsSwiftPMTests {
  @Test(arguments: [
    SSHRemoteCapabilityDiagnosticResult.succeeded, .failed, .cancelled,
  ])
  func authenticationWaitRecordsOnlyBoundedFacts(_ result: SSHRemoteCapabilityDiagnosticResult)
    async
  {
    let events = LockedDiagnosticEvents()
    do {
      try await SSHRemoteCapabilityRuntimeCoordinator.waitForAuthentication(
        diagnosticHandler: events.append,
        authenticate: {
          if result == .failed { throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable }
          if result == .cancelled { throw CancellationError() }
        })
      #expect(result == .succeeded)
    } catch {
      #expect(result != .succeeded)
    }
    #expect(events.values.map(\.result) == [.started, result])
    #expect(events.values.allSatisfy { $0.operation == .waitForAuthentication && $0.role == nil })
    #expect(events.values.first?.durationMilliseconds == nil)
    #expect(
      events.values.last?.durationMilliseconds.map {
        (0...SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds).contains($0)
      } == true)
    #expect(events.values.last?.diagnostic == (result == .failed ? .preHandshakeUnavailable : nil))
  }

  @Test func cancelledShellInstallPreservesBestEffortFallback() async throws {
    let fixture = try BundleFixture()
    let selection = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
      .select(platform: .linuxAMD64).selection
    let events = LockedDiagnosticEvents()
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: CancelledIntegrationExecutor(),
      diagnosticHandler: events.append)
    await coordinator.installShellIntegrationBestEffort(
      selection: selection, expected: SSHRemoteHelperExpectation(selection: selection),
      nonce: String(repeating: "a", count: 32))
    #expect(events.values.map(\.result) == [.started, .cancelled])
    #expect(events.values.last?.durationMilliseconds != nil)
    #expect(events.values.last?.diagnostic == nil)
  }

  @Test(arguments: [
    SSHCapabilityProcessRole.probe, .upload, .bootstrap, .cleanup,
  ])
  func blockingExecutorPreservesActualLocalSpawnFailure(
    _ role: SSHCapabilityProcessRole
  ) async throws {
    let profile = try SSHProfile(
      displayName: "Spawn failure",
      address: "spawn-failure.invalid",
      authenticationMode: .interactive,
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
    let generation = SSHCapabilityConnectionGeneration()
    let contract = try await SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(
        executablePath: "/missing/SSH_REMOTE_CAPABILITY_SPAWN_PATH_SENTINEL"
      )
    ).resolve(
      paneContentID: "spawn-failure",
      generation: generation,
      launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      capturedEnvironment: [:]
    )
    let executor = SSHRemoteHelperAdapterExecutor(
      contract: contract,
      adapter: SSHCapabilityProcessAdapter()
    )
    let request = SSHRemoteHelperProcessRequest(
      role: role,
      shellCommand: try SSHRemoteHelperShellCommand(
        script: "printf SSH_REMOTE_CAPABILITY_SPAWN_COMMAND_SENTINEL",
        arguments: []
      )
    )

    do {
      _ = try await executor.run(request)
      Issue.record("Expected local process launch failure")
    } catch let error as SSHRemoteHelperBootstrapError {
      #expect(error == .localProcessLaunchFailure)
      let description = String(describing: error)
      #expect(!description.contains("SSH_REMOTE_CAPABILITY_SPAWN_PATH_SENTINEL"))
      #expect(!description.contains("SSH_REMOTE_CAPABILITY_SPAWN_COMMAND_SENTINEL"))
    } catch {
      Issue.record("Unexpected error type")
    }
  }

  @Test func localPreparationFactsMapWithoutExposingThrownErrors() {
    let cases: [(any Error, SSHRemoteHelperBootstrapError)] = [
      (SSHCapabilityArgvBuilderError.invalidHost, .localProcessLaunchFailure),
      (SSHCapabilityStreamingProcessError.spawnFailed, .localProcessLaunchFailure),
      (SSHCapabilitySpawnAuthorizationError.alreadyConsumed, .localProcessLaunchFailure),
      (CancellationError(), .preHandshakeUnavailable),
    ]

    for (error, expected) in cases {
      #expect(SSHRemoteHelperBootstrapCoordinator.bootstrapError(for: error) == expected)
    }
  }

  @Test func preHandshakeFailureMatrixNeverClassifiesOpenSSHText() {
    let cases:
      [(
        exitCode: Int32, timedOut: Bool, cancelled: Bool, stdoutTruncated: Bool,
        stderrTruncated: Bool, stdout: String, stderr: String
      )] = [
        (
          255, false, false, false, false, "SSH_REMOTE_CAPABILITY_UNKNOWN_HOST_OUTPUT",
          "Could not resolve hostname SSH_REMOTE_CAPABILITY_UNKNOWN_HOST"
        ),
        (
          255, false, false, false, false, "SSH_REMOTE_CAPABILITY_TRUST_OUTPUT",
          "REMOTE HOST IDENTIFICATION HAS CHANGED SSH_REMOTE_CAPABILITY_TRUST"
        ),
        (
          255, false, false, false, false, "SSH_REMOTE_CAPABILITY_AUTH_OUTPUT",
          "Permission denied SSH_REMOTE_CAPABILITY_AUTHENTICATION"
        ),
        (
          0, true, false, false, false, "SSH_REMOTE_CAPABILITY_TIMEOUT_OUTPUT",
          "SSH_REMOTE_CAPABILITY_TIMEOUT"
        ),
        (
          0, false, true, false, false, "SSH_REMOTE_CAPABILITY_CANCELLED_OUTPUT",
          "SSH_REMOTE_CAPABILITY_CANCELLED"
        ),
        (0, false, false, true, false, "SSH_REMOTE_CAPABILITY_STDOUT_TRUNCATED", ""),
        (0, false, false, false, true, "", "SSH_REMOTE_CAPABILITY_STDERR_TRUNCATED"),
        (
          1, false, false, false, false, "SSH_REMOTE_CAPABILITY_REMOTE_PAYLOAD_OUTPUT",
          "SSH_REMOTE_CAPABILITY_REMOTE_PAYLOAD"
        ),
      ]

    for role in SSHCapabilityProcessRole.allCases {
      for item in cases {
        let result = SSHCapabilityProcessResult(
          identity: SSHCapabilityProcessIdentity(
            paneContentID: "failure-matrix",
            generation: SSHCapabilityConnectionGeneration(),
            role: role
          ),
          stdout: Data(item.stdout.utf8),
          stderr: Data(item.stderr.utf8),
          exitCode: item.exitCode,
          timedOut: item.timedOut,
          cancelled: item.cancelled,
          stdoutTruncated: item.stdoutTruncated,
          stderrTruncated: item.stderrTruncated,
          processID: nil,
          processGroupID: nil,
          wasReaped: true,
          processGroupTerminated: true
        )

        let diagnostic = SSHRemoteHelperAdapterExecutor.preHandshakeDiagnostic(for: result)
        #expect(diagnostic == .preHandshakeUnavailable)
        let diagnosticValue = String(describing: diagnostic)
        #expect(!diagnosticValue.contains(item.stdout))
        #expect(!diagnosticValue.contains(item.stderr))
      }
    }
  }
}

private struct CancelledIntegrationExecutor: SSHRemoteHelperProcessExecuting {
  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    throw CancellationError()
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    throw CancellationError()
  }
}
