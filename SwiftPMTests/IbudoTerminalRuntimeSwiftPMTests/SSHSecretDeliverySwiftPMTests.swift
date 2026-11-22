import AppKit
import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct SSHSecretDeliverySwiftPMTests {
  @Test func registryRejectsInvalidStateBeforeAdapterDelivery() throws {
    let adapter = RecordingSecretDeliveryAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let missingPane = PaneContentID("secret-missing")
    let generation = SSHProcessGeneration()

    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: missingPane, expectedGeneration: generation
      ) == .unavailable
    )

    let localPane = PaneContentID("secret-local")
    registry.entries[localPane] = Entry(paneContentID: localPane, state: .running)
    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: localPane, expectedGeneration: generation
      ) == .unavailable
    )

    let noLifecyclePane = PaneContentID("secret-no-lifecycle")
    registry.entries[noLifecyclePane] = Entry(
      paneContentID: noLifecyclePane,
      state: .running,
      isSSH: true
    )
    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: noLifecyclePane, expectedGeneration: generation
      ) == .unavailable
    )

    for state in TerminalRuntimeState.allSecretRejectedStates {
      let paneID = PaneContentID("secret-\(state.rawValue)")
      registry.entries[paneID] = Entry(paneContentID: paneID, state: state, isSSH: true)
      #expect(
        registry.deliverSSHSecret(
          Data("secret".utf8), to: paneID, expectedGeneration: generation
        ) == .unavailable
      )
    }

    #expect(adapter.requests.isEmpty)
  }

  @Test func registryRequiresRunningLifecycleAndMatchingGeneration() throws {
    let adapter = RecordingSecretDeliveryAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("secret-generation")
    registry.entries[paneID] = Entry(paneContentID: paneID, state: .running, isSSH: true)

    let launching = registry.sshProcessLifecycleStore.beginGeneration(for: paneID)
    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: paneID, expectedGeneration: launching.generation
      ) == .unavailable
    )
    #expect(adapter.requests.isEmpty)

    _ = registry.sshProcessLifecycleStore.apply(
      .execSucceeded,
      paneContentID: paneID,
      generation: launching.generation
    )
    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: paneID, expectedGeneration: SSHProcessGeneration()
      ) == .unavailable
    )
    #expect(adapter.requests.isEmpty)

    #expect(
      registry.deliverSSHSecret(
        Data("secret".utf8), to: paneID, expectedGeneration: launching.generation
      ) == .delivered
    )
    #expect(adapter.requests.count == 1)
  }

  @Test func registrySupportQueryDoesNotDeliver() {
    let adapter = RecordingSecretDeliveryAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("secret-support")
    registry.entries[paneID] = Entry(paneContentID: paneID, state: .running, isSSH: true)
    let snapshot = registry.sshProcessLifecycleStore.beginGeneration(for: paneID)
    _ = registry.sshProcessLifecycleStore.apply(
      .execSucceeded,
      paneContentID: paneID,
      generation: snapshot.generation)

    #expect(
      registry.supportsSSHSecretDelivery(
        to: paneID,
        expectedGeneration: snapshot.generation))
    #expect(adapter.requests.isEmpty)
  }

  @Test func registryRejectsEveryNonrunningLifecycleState() {
    let adapter = RecordingSecretDeliveryAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)

    for targetState in [
      SSHProcessState.launching,
      .launchFailed,
      .cancelled,
      .exited,
    ] {
      let paneID = PaneContentID("secret-lifecycle-\(targetState.rawValue)")
      registry.entries[paneID] = Entry(paneContentID: paneID, state: .running, isSSH: true)
      let snapshot = registry.sshProcessLifecycleStore.beginGeneration(for: paneID)
      switch targetState {
      case .launching:
        break
      case .launchFailed:
        _ = registry.sshProcessLifecycleStore.apply(
          .launchFailed(.runtimeUnavailable),
          paneContentID: paneID,
          generation: snapshot.generation
        )
      case .cancelled:
        _ = registry.sshProcessLifecycleStore.cancel(
          paneContentID: paneID,
          generation: snapshot.generation
        )
      case .exited:
        _ = registry.sshProcessLifecycleStore.apply(
          .execSucceeded,
          paneContentID: paneID,
          generation: snapshot.generation
        )
        _ = registry.sshProcessLifecycleStore.apply(
          .exited(status: .exited(code: 0), runtimeDurationNanos: nil),
          paneContentID: paneID,
          generation: snapshot.generation
        )
      case .notStarted, .running:
        Issue.record("Unexpected lifecycle state in rejection fixture")
      }

      #expect(
        registry.deliverSSHSecret(
          Data("secret".utf8), to: paneID, expectedGeneration: snapshot.generation
        ) == .unavailable
      )
    }

    #expect(adapter.requests.isEmpty)
  }

  @Test func unsupportedAdapterRejectsWithoutPasteboardUse() {
    let pasteboard = RecordingTerminalPasteboard(initialText: "keep")
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingTerminalRuntimeAdapter(),
      pasteboard: pasteboard
    )
    let paneID = PaneContentID("secret-unsupported")
    registry.entries[paneID] = Entry(paneContentID: paneID, state: .running, isSSH: true)
    let snapshot = registry.sshProcessLifecycleStore.beginGeneration(for: paneID)
    _ = registry.sshProcessLifecycleStore.apply(
      .execSucceeded,
      paneContentID: paneID,
      generation: snapshot.generation
    )

    #expect(
      registry.deliverSSHSecret(
        Data([0, 10, 13, 255]), to: paneID, expectedGeneration: snapshot.generation
      ) == .unavailable
    )
    #expect(pasteboard.operations.isEmpty)
  }

  @Test func adapterRejectsMissingClosedAndMismatchedSessions() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("secret-session-state")

    _ = registry.prepareSSHTerminal(sshProcessEvidencePreparationRequest(paneContentID: paneID))
    let generation = try #require(registry.sshProcessSnapshot(for: paneID)?.generation)
    #expect(
      adapter.deliverSSHSecret(Data("secret".utf8), to: paneID, expectedGeneration: generation)
        == .unavailable
    )

    adapter.terminalDidAttachSurface(paneID)
    let session = try #require(factory.startedSessions.first)
    #expect(
      adapter.deliverSSHSecret(
        Data("secret".utf8),
        to: paneID,
        expectedGeneration: SSHProcessGeneration()
      ) == .unavailable
    )

    session.generationOverride = SSHProcessGeneration()
    #expect(
      registry.deliverSSHSecret(Data("secret".utf8), to: paneID, expectedGeneration: generation)
        == .unavailable
    )

    session.generationOverride = generation
    adapter.handles[paneID]?.sshSession = nil
    #expect(
      adapter.deliverSSHSecret(Data("secret".utf8), to: paneID, expectedGeneration: generation)
        == .unavailable
    )
    adapter.handles[paneID]?.sshSession = session
    session.close()
    #expect(
      registry.deliverSSHSecret(Data("secret".utf8), to: paneID, expectedGeneration: generation)
        == .unavailable
    )
    #expect(session.secretWriteRequests.isEmpty)
  }

  @Test func reconnectRejectsPriorGenerationAndUsesNoGeneralInputPath() throws {
    let pasteboard = RecordingTerminalPasteboard(initialText: "keep")
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    let paneID = PaneContentID("secret-reconnect")

    _ = registry.prepareSSHTerminal(sshProcessEvidencePreparationRequest(paneContentID: paneID))
    adapter.terminalDidAttachSurface(paneID)
    let oldGeneration = try #require(registry.sshProcessSnapshot(for: paneID)?.generation)
    registry.destroy(paneID)
    _ = registry.prepareSSHTerminal(sshProcessEvidencePreparationRequest(paneContentID: paneID))
    adapter.terminalDidAttachSurface(paneID)
    let newGeneration = try #require(registry.sshProcessSnapshot(for: paneID)?.generation)
    let session = try #require(factory.startedSessions.last)
    let bytes = Data([0, 10, 13, 27, 255])

    #expect(
      registry.deliverSSHSecret(bytes, to: paneID, expectedGeneration: oldGeneration)
        == .unavailable
    )
    #expect(
      registry.deliverSSHSecret(bytes, to: paneID, expectedGeneration: newGeneration)
        == .delivered
    )
    #expect(session.secretWriteRequests == [bytes])
    #expect(session.writes.isEmpty)
    #expect(pasteboard.operations.isEmpty)
  }

  @Test func writerRetriesEINTRAndCompletesPositivePartialWrites() {
    var calls = 0
    var requestedCounts: [Int] = []
    let bytes = Data([1, 2, 3, 4])

    let result = SSHSecretPTYWriter.write(bytes, to: 9) { _, _, count in
      calls += 1
      requestedCounts.append(count)
      if calls == 1 {
        errno = EINTR
        return -1
      }
      return calls == 2 ? 1 : count
    }

    #expect(result == .delivered)
    #expect(requestedCounts == [4, 4, 3])
  }

  @Test(arguments: [0, -1])
  func writerClassifiesFailureBeforeDelivery(_ returnValue: Int) {
    errno = EIO
    #expect(
      SSHSecretPTYWriter.write(Data([1, 2]), to: 9) { _, _, _ in returnValue }
        == .failedBeforeDelivery
    )
  }

  @Test(arguments: [0, -1])
  func writerClassifiesFailureAfterPositiveWriteAsMayBePartial(_ returnValue: Int) {
    var calls = 0
    errno = EIO
    #expect(
      SSHSecretPTYWriter.write(Data([1, 2]), to: 9) { _, _, _ in
        calls += 1
        return calls == 1 ? 1 : returnValue
      } == .failedMayBePartial
    )
    #expect(calls == 2)
  }
}

extension TerminalRuntimeState {
  fileprivate static let allSecretRejectedStates: [TerminalRuntimeState] = [
    .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .closing, .destroyed, .failed,
  ]
}

@MainActor
private final class RecordingSecretDeliveryAdapter: TerminalRuntimeAdapter,
  SSHSecretDeliveringAdapter
{
  struct Request: Equatable {
    let bytes: Data
    let paneContentID: PaneContentID
    let generation: SSHProcessGeneration
  }

  var requests: [Request] = []

  func supportsSSHSecretDelivery(
    to _: PaneContentID,
    expectedGeneration _: SSHProcessGeneration
  ) -> Bool {
    true
  }

  func deliverSSHSecret(
    _ bytes: Data,
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult {
    requests.append(
      Request(bytes: bytes, paneContentID: paneContentID, generation: expectedGeneration)
    )
    return .delivered
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
