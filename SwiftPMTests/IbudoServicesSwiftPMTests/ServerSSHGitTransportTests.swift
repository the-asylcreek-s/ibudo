import Foundation
import XCTest

@testable import IbudoCore
@testable import IbudoServices

final class ServerSSHGitTransportTests: XCTestCase {
  func testCheckoutReleasesManagedLeaseBeforePanelRefresh() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    let backend = GitHubRemoteBackend(
      transport: fixture.transport, receipt: fixture.receipt, binding: binding)
    let facts = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(
      presentation: try facts.presentation(), localRepositoryID: backend.repositoryID,
      localFullRef: "refs/heads/main", localHeadObjectID: facts.localOID,
      workingTreeDirty: false)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(
      runner: RecordingNativeCheckoutRunner([.success()]), queue: GitOperationQueue(),
      coordinator: coordinator,
      observe: {
        _ = try await GitHubEnvironmentScope.current?.remoteContext()
        return context
      },
      refreshLocal: { _ in
        let before = await fixture.wire.counts()
        XCTAssertEqual(before.acquires, 1)
        XCTAssertEqual(before.releases, 1, "Checkout must release before a separate refresh lease")
        XCTAssertNil(GitHubEnvironmentScope.current)
        do {
          _ = try await fixture.transport.performGit(
            fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
        } catch { XCTFail("Refresh failed: \(error)") }
      }, refreshCurrentPullRequest: {})
    let authorization = try await service.prepare(context)
    let result = await service.checkout(authorization, operationID: "checkout", backend: backend)
    XCTAssertEqual(result, .succeeded)
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.acquires, 2)
    XCTAssertEqual(counts.releases, 2)
  }

  func testWatchFollowsTheRepositoryThroughTheOwnersSSHWatch() async throws {
    let fixture = try Fixture()
    _ = try await fixture.discover()
    let subscription = await fixture.transport.startWatching(
      GitRepositoryID(root: "/project", endpoint: fixture.receipt.endpoint), scope: .all)
    defer { subscription.stop() }
    guard case .started = subscription.startOutcome else { return XCTFail("\(subscription.startOutcome)") }
    _ = try await fixture.wire.watchPolls(atLeast: 2)
    let watches = await fixture.wire.counts().watches
    XCTAssertEqual(watches.first?.root, "/project")
    XCTAssertEqual(watches.first?.repository, "repository")
    XCTAssertEqual(watches.first?.after, [])
    XCTAssertEqual(watches[1].after, [1])
    XCTAssertEqual(watches.prefix(2).map(\.noise), [["read-1"], ["read-2"]])
    // The long poll must fit the transport's deadline and outlast the helper's 20 s wait.
    for watch in watches {
      XCTAssertLessThanOrEqual(watch.timeout, UnixServerServiceTransport.maxTimeout)
      XCTAssertGreaterThan(watch.timeout, 20)
    }
  }

  func testWatchThatTheHelperOrTheOwnerCannotDoEndsTheStartAsUnsupported() async throws {
    for mode in [ManagedGitWire.Mode.helperCannotWatch, .ownerWithoutWatch] {
      let fixture = try Fixture()
      _ = try await fixture.discover()
      await fixture.wire.setMode(mode)
      let subscription = await fixture.transport.startWatching(
        GitRepositoryID(root: "/project", endpoint: fixture.receipt.endpoint), scope: .all)
      XCTAssertEqual(subscription.startOutcome, .failed(diagnosticCode: gitWatchUnsupportedCode), "\(mode)")
    }
  }

  func testInterruptedReadDoesNotPoisonCapture() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    var read = fixture.request(binding)
    read.arguments = ["rev-list", "--count", "HEAD"]
    await fixture.wire.setMode(.interruptedResult)
    do {
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Expected interrupted read")
    } catch {
      XCTAssertEqual(
        error as? GitRemoteTransportError,
        .interrupted(didStart: true, dispatched: true))
    }
    await fixture.wire.setMode(.normal)
    let rediscovered = try await fixture.discover()
    XCTAssertEqual(rediscovered, binding)
    _ = try await fixture.transport.performGit(
      read, receipt: fixture.receipt, input: Data(), onStart: {})
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 2)
    XCTAssertEqual(counts.acquires, 0)
  }

  func testTransientConnectionReadFailureDoesNotPoisonCapture() async throws {
    for mode in [ManagedGitWire.Mode.connectionTimeout, .connectionDisconnected] {
      let fixture = try Fixture()
      let binding = try await fixture.discover()
      var read = fixture.request(binding)
      read.arguments = ["status", "--porcelain=v2", "-z"]
      await fixture.wire.setMode(mode)
      do {
        _ = try await fixture.transport.performGit(
          read, receipt: fixture.receipt, input: Data(), onStart: {})
        XCTFail("Expected transient connection failure")
      } catch {
        XCTAssertEqual(
          error as? ServerServiceError,
          mode == .connectionTimeout ? .timeout : .disconnected)
      }
      await fixture.wire.setMode(.normal)
      let rediscovered = try await fixture.discover()
      XCTAssertEqual(rediscovered, binding)
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      let counts = await fixture.wire.counts()
      XCTAssertEqual(counts.starts, 1)
    }
  }

  func testCancelledReadPreflightAndDispatchedReadDoNotPoisonCapture() async throws {
    for mode in [ManagedGitWire.Mode.cancelledConnectionRead, .cancelledCommand] {
      let fixture = try Fixture()
      let binding = try await fixture.discover()
      var read = fixture.request(binding)
      read.arguments = ["status", "--porcelain=v2", "-z"]
      await fixture.wire.setMode(mode)
      let cancelled = Task { [read] in
        do {
          _ = try await fixture.transport.performGit(
            read, receipt: fixture.receipt, input: Data(), onStart: {})
          XCTFail("Expected cancelled read")
        } catch {}
      }
      await fixture.wire.waitForBlockedRequest()
      cancelled.cancel()
      await cancelled.value
      await fixture.wire.setMode(.normal)
      let rediscovered = try await fixture.discover()
      XCTAssertEqual(rediscovered, binding)
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      let counts = await fixture.wire.counts()
      XCTAssertEqual(counts.starts, mode == .cancelledCommand ? 3 : 2)
    }
  }

  func testCancelledDispatchedMutationStillPoisonsCapture() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.cancelledCommand)
    let cancelled = Task {
      do {
        _ = try await fixture.transport.performGit(
          fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
        XCTFail("Expected cancelled mutation")
      } catch {
        XCTAssertEqual(
          error as? GitRemoteTransportError, .interrupted(didStart: false, dispatched: true))
      }
    }
    await fixture.wire.waitForBlockedRequest()
    cancelled.cancel()
    await cancelled.value
    await fixture.wire.setMode(.normal)
    do {
      _ = try await fixture.discover()
      XCTFail("Unresolved mutation must preserve poisoned capture")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 1)
  }

  func testCancelledGitHubScopedReadDoesNotPoisonCapture() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    let context = try await fixture.transport.performGitHub(
      begin, receipt: fixture.receipt, input: Data()
    ).result.context
    var read = fixture.request(binding)
    read.arguments = ["rev-parse", "HEAD"]
    read.githubContext = try XCTUnwrap(context)
    await fixture.wire.setMode(.cancelledCommand)
    let cancelled = Task { [read] in
      do {
        _ = try await fixture.transport.performGit(
          read, receipt: fixture.receipt, input: Data(), onStart: {})
        XCTFail("Expected cancelled contextual read")
      } catch {}
    }
    await fixture.wire.waitForBlockedRequest()
    cancelled.cancel()
    await cancelled.value
    await fixture.wire.setMode(.normal)
    var end = GitHubRemoteRequest(method: .end)
    end.repository = binding.token
    end.root = binding.root
    end.context = context
    // The cancelled workflow loses its own lease; cleanup is best effort, as in production.
    _ = try? await fixture.transport.performGitHub(end, receipt: fixture.receipt, input: Data())
    let rediscovered = try await fixture.discover()
    XCTAssertEqual(rediscovered, binding)
  }

  func testCancelledGitHubReadsPreserveCaptureButMutationDoesNot() async throws {
    for (method, semantics) in [
      (GitHubRemoteMethod.inspect, "read"), (.http, "read"), (.http, "mutation"),
    ] {
      let fixture = try Fixture()
      let binding = try await fixture.discover()
      var request = GitHubRemoteRequest(method: .begin)
      request.repository = binding.token
      request.root = binding.root
      let context = try await fixture.transport.performGitHub(
        request, receipt: fixture.receipt, input: Data()
      ).result.context
      var inspect = GitHubRemoteRequest(method: method)
      inspect.semantics = semantics
      inspect.repository = binding.token
      inspect.root = binding.root
      inspect.context = context
      await fixture.wire.setMode(.cancelledCommand)
      let cancelled = Task { [inspect] in
        _ = try? await fixture.transport.performGitHub(
          inspect, receipt: fixture.receipt, input: Data())
      }
      await fixture.wire.waitForBlockedRequest()
      cancelled.cancel()
      await cancelled.value
      await fixture.wire.setMode(.normal)
      if semantics == "mutation" {
        do {
          _ = try await fixture.discover()
          XCTFail("Cancelled HTTP mutation must invalidate capture")
        } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
      } else {
        let rediscovered = try await fixture.discover()
        XCTAssertEqual(rediscovered, binding)
      }
    }
  }

  func testCancellationDoesNotHideConnectionGenerationMismatch() async throws {
    let fixture = try Fixture()
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: fixture.receipt.terminalTarget.paneContentID,
      cwdSource: .sshRemote, path: "/project", remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: "session", remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil)
    let replacement = try XCTUnwrap(
      GitRemoteExecutionReceipt(endpoint: fixture.receipt.endpoint, terminalTarget: target))
    await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      var discovery = GitRemoteRequest(method: .discover)
      discovery.cwd = "/project"
      do {
        _ = try await fixture.transport.performGit(
          discovery, receipt: replacement, input: Data(), onStart: {})
        XCTFail("Connection mismatch must reject even in a cancelled task")
      } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    }.value
    do {
      _ = try await fixture.discover()
      XCTFail("Connection mismatch must still invalidate capture")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
  }

  func testGitHubSupportUsesGitChannelWithoutPrimaryGitHubCapability() async throws {
    let fixture = try Fixture()
    let supported = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertTrue(supported)
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.capabilities, 1)
    XCTAssertEqual(counts.starts, 0)
    XCTAssertEqual(counts.acquires, 0)
  }

  func testMissingGitHubCapabilityRejectsBeforeLeaseOrCommand() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.noGitHub)
    let supported = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertFalse(supported)
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    do {
      _ = try await fixture.transport.performGitHub(begin, receipt: fixture.receipt, input: Data())
      XCTFail("GitHub must require negotiated Git channel support")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .unavailable) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.capabilities, 2)
    XCTAssertEqual(counts.starts, 0)
    XCTAssertEqual(counts.acquires, 0)
  }

  func testHelperReplacementDuringCapabilityQueryRejectsBeforeDispatch() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.newHelperAfterCapabilities)
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    do {
      _ = try await fixture.transport.performGitHub(begin, receipt: fixture.receipt, input: Data())
      XCTFail("Capabilities from a replaced helper must reject")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.capabilities, 1)
    XCTAssertEqual(counts.starts, 0)
    XCTAssertEqual(counts.acquires, 0)
  }

  func testInterruptedCaptureIsPoisonedBeforeSuspendedLeaseCleanup() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.interruptedSlowRelease)
    let first = Task {
      do {
        _ = try await fixture.transport.performGit(
          fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
        XCTFail("Expected interruption")
      } catch {}
    }
    await fixture.wire.waitForBlockedRelease()
    do {
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Capture must reject while cleanup is pending")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    await fixture.wire.finishBlockedRelease()
    await first.value
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 1)
  }

  func testCompletedInterruptedReceiptPoisonsCapture() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.interruptedResult)
    do {
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Completed receipt must preserve uncertain helper outcome")
    } catch {
      XCTAssertEqual(
        error as? GitRemoteTransportError,
        .interrupted(didStart: true, dispatched: true))
    }
    do {
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Uncertain capture must reject following command")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.releases, 1)
  }

  func testGitHubUncertaintyAndLateValidationReleaseRetainedLease() async throws {
    for mode in [ManagedGitWire.Mode.githubUncertain, .newHelperAfterReply] {
      let fixture = try Fixture()
      let binding = try await fixture.discover()
      var begin = GitHubRemoteRequest(method: .begin)
      begin.repository = binding.token
      begin.root = binding.root
      let opened = try await fixture.transport.performGitHub(
        begin, receipt: fixture.receipt, input: Data())
      var request = GitHubRemoteRequest(method: .http)
      request.repository = binding.token
      request.root = binding.root
      request.context = try XCTUnwrap(opened.result.context)
      await fixture.wire.setMode(mode)
      do {
        _ = try await fixture.transport.performGitHub(
          request, receipt: fixture.receipt, input: Data())
        XCTFail("Expected uncertain GitHub result")
      } catch {
        XCTAssertEqual(
          error as? GitRemoteTransportError,
          .interrupted(didStart: false, dispatched: true))
      }
      let counts = await fixture.wire.counts()
      XCTAssertEqual(counts.acquires, 1)
      XCTAssertEqual(counts.releases, 1, "Invalidated context must stop renewing")
    }
  }

  func testLostStartReplyQueriesExactOwnerReceiptWithoutReplayingAndBoundsInput() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.lostReply)
    let input = Data(repeating: 1, count: 70_000)
    var request = fixture.request(binding)
    request.inputBytes = input.count
    let response = try await fixture.transport.performGit(
      request, receipt: fixture.receipt, input: input, onStart: {})
    XCTAssertEqual(response.stdout, Data("output".utf8))
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.statuses, 1)
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
    XCTAssertEqual(counts.chunks.sorted(), [4_464, 32_768, 32_768])
    XCTAssertLessThan(counts.maxEnvelope, 65_536)
  }

  func testUncertainDispatchedMutationBlocksFollowingCommand() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    await fixture.wire.setMode(.unknown)
    do {
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Expected uncertain mutation")
    } catch {
      XCTAssertEqual(
        error as? GitRemoteTransportError, .interrupted(didStart: false, dispatched: true))
    }
    do {
      _ = try await fixture.transport.performGit(
        fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Following command must stop")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 1)
  }

  func testEpochAndHelperReplacementRejectBeforeDispatch() async throws {
    for mode in [ManagedGitWire.Mode.newEpoch, .newHelper] {
      let fixture = try Fixture()
      let binding = try await fixture.discover()
      await fixture.wire.setMode(mode)
      do {
        _ = try await fixture.transport.performGit(
          fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
        XCTFail("Replaced owner/session must reject")
      } catch {}
      let counts = await fixture.wire.counts()
      XCTAssertEqual(counts.starts, 0)
      XCTAssertEqual(counts.acquires, 0)
    }
  }

  func testGitHubContextSharesLeaseWithGitAndRemainsServerAuthenticated() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    let response = try await fixture.transport.performGitHub(
      begin, receipt: fixture.receipt, input: Data())
    let context = try XCTUnwrap(response.result.context)
    var request = fixture.request(binding)
    request.githubContext = context
    _ = try await fixture.transport.performGit(
      request, receipt: fixture.receipt, input: Data(), onStart: {})
    var end = GitHubRemoteRequest(method: .end)
    end.repository = binding.token
    end.root = binding.root
    end.context = context
    _ = try await fixture.transport.performGitHub(end, receipt: fixture.receipt, input: Data())
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
    XCTAssertEqual(counts.leases, ["lease", "lease", "lease"])
  }

  func testGitHubReadHoldsTheLeaseOnlyWhileAGitCommandRuns() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    let repository = GitRepositoryID(root: binding.root, endpoint: fixture.receipt.endpoint)
    try await GitHubEnvironmentScope.withRepository(repository, leasePurpose: .read) {
      var begin = GitHubRemoteRequest(method: .begin)
      begin.repository = binding.token
      begin.root = binding.root
      let response = try await fixture.transport.performGitHub(
        begin, receipt: fixture.receipt, input: Data())
      var request = fixture.request(binding)
      request.githubContext = response.result.context
      _ = try await fixture.transport.performGit(
        request, receipt: fixture.receipt, input: Data(), onStart: {})
      var counts = await fixture.wire.counts()
      XCTAssertEqual(counts.acquires, 1)
      XCTAssertEqual(counts.releases, 1)
      var end = GitHubRemoteRequest(method: .end)
      end.repository = binding.token
      end.root = binding.root
      end.context = response.result.context
      _ = try await fixture.transport.performGitHub(end, receipt: fixture.receipt, input: Data())
      counts = await fixture.wire.counts()
      XCTAssertEqual(counts.leases, ["", "lease", ""])
    }
  }

  func testPanelReadDoesNotContendWithRetainedCheckoutLease() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    var begin = GitHubRemoteRequest(method: .begin)
    begin.repository = binding.token
    begin.root = binding.root
    let response = try await fixture.transport.performGitHub(
      begin, receipt: fixture.receipt, input: Data())
    var read = fixture.request(binding)
    for arguments in [
      ["status", "--porcelain=v2", "-z"], ["merge-base", "refs/heads/main", "HEAD"],
    ] {
      read.arguments = arguments
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
    }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.acquires, 1, "Watcher reads must not wait for the checkout lease")
    XCTAssertEqual(counts.leases, ["lease", "", ""])
    var end = GitHubRemoteRequest(method: .end)
    end.repository = binding.token
    end.root = binding.root
    end.context = response.result.context
    _ = try await fixture.transport.performGitHub(end, receipt: fixture.receipt, input: Data())
  }

  func testUnknownRepositoryTokenCannotStartWork() async throws {
    let fixture = try Fixture()
    let binding = try await fixture.discover()
    var request = fixture.request(binding)
    request.repository = "other-owner-token"
    do {
      _ = try await fixture.transport.performGit(
        request, receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Unbound token must reject")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .invalidRepository) }
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.starts, 0)
  }

  func testReadsInsideTheFreshnessWindowSkipConnectionChecks() async throws {
    let fixture = try Fixture(freshness: .seconds(60))
    let binding = try await fixture.discover()
    var read = fixture.request(binding)
    read.arguments = ["status", "--porcelain=v2", "-z"]
    let before = await fixture.wire.counts().connectionReads
    for _ in 0..<3 {
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
    }
    let afterReads = await fixture.wire.counts().connectionReads
    XCTAssertEqual(afterReads, before, "Read-only commands reuse the last successful check")
    _ = try await fixture.transport.performGit(
      fixture.request(binding), receipt: fixture.receipt, input: Data(), onStart: {})
    let afterMutation = await fixture.wire.counts().connectionReads
    XCTAssertEqual(afterMutation - afterReads, 2, "Mutations check before and after dispatch")
  }

  func testFailedReadForcesAFreshConnectionCheck() async throws {
    let fixture = try Fixture(freshness: .seconds(60))
    let binding = try await fixture.discover()
    var read = fixture.request(binding)
    read.arguments = ["rev-list", "--count", "HEAD"]
    await fixture.wire.setMode(.interruptedResult)
    let before = await fixture.wire.counts().connectionReads
    do {
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Expected interrupted read")
    } catch {}
    await fixture.wire.setMode(.normal)
    _ = try await fixture.transport.performGit(
      read, receipt: fixture.receipt, input: Data(), onStart: {})
    let after = await fixture.wire.counts().connectionReads
    XCTAssertEqual(after - before, 1, "One re-check after the failure; the next read reuses it")
  }

  func testLostHelperAfterAFailedReadStillPoisonsCapture() async throws {
    let fixture = try Fixture(freshness: .seconds(60))
    let binding = try await fixture.discover()
    var read = fixture.request(binding)
    read.arguments = ["rev-list", "--count", "HEAD"]
    await fixture.wire.setMode(.newHelperAfterFailedStart)
    do {
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("Expected failed read")
    } catch {}
    do {
      _ = try await fixture.transport.performGit(
        read, receipt: fixture.receipt, input: Data(), onStart: {})
      XCTFail("A replaced helper must stop following reads")
    } catch { XCTAssertEqual(error as? GitRemoteTransportError, .staleContext) }
  }

  func testGitHubCapabilityIsNegotiatedOncePerCapture() async throws {
    let fixture = try Fixture(freshness: .seconds(60))
    let binding = try await fixture.discover()
    for _ in 0..<3 {
      var begin = GitHubRemoteRequest(method: .begin)
      begin.repository = binding.token
      begin.root = binding.root
      let opened = try await fixture.transport.performGitHub(
        begin, receipt: fixture.receipt, input: Data())
      var end = GitHubRemoteRequest(method: .end)
      end.repository = binding.token
      end.root = binding.root
      end.context = opened.result.context
      _ = try await fixture.transport.performGitHub(end, receipt: fixture.receipt, input: Data())
    }
    let supported = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertTrue(supported)
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.capabilities, 1)
  }

  func testCachedGitHubCapabilityDoesNotSurviveHelperReplacement() async throws {
    let fixture = try Fixture(freshness: .zero)
    _ = try await fixture.discover()
    let first = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertTrue(first)
    await fixture.wire.setMode(.newHelper)
    let afterReplacement = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertFalse(afterReplacement)
    await fixture.wire.setMode(.normal)
    let stillPoisoned = await fixture.transport.supportsGitHub(receipt: fixture.receipt)
    XCTAssertFalse(stillPoisoned, "Replacement poisons the capture; the cached answer is gone")
    let counts = await fixture.wire.counts()
    XCTAssertEqual(counts.capabilities, 1)
  }

  private struct Fixture {
    let wire = ManagedGitWire()
    let noise = NoiseNames()
    let transport: ServerSSHGitTransport
    let receipt: GitRemoteExecutionReceipt
    /// Legacy cases check the connection before every command; pass a window to test caching.
    init(freshness: Duration = .zero) throws {
      let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
        .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
      let target = TerminalContextTarget(
        locality: .remote, paneContentID: "git-test", cwdSource: .sshRemote, path: "/project",
        remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "session",
        remoteSession: nil, remoteTool: nil, registrationGeneration: nil)
      receipt = try XCTUnwrap(
        GitRemoteExecutionReceipt(
          endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)), terminalTarget: target))
      let resource = ServerSSHConnectionResource(
        owner: .init(serverID: "installation", epoch: "epoch"), connectionID: "connection",
        generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
      transport = ServerSSHGitTransport(
        service: ServerSSHService(client: ServerServiceClient(transport: wire)),
        connection: .init(resource: resource, sessionID: "session"), receipt: receipt,
        validationFreshness: freshness, watchNoise: { [noise] in await noise.next() })
    }
    func discover() async throws -> GitRemoteRepositoryBinding {
      var request = GitRemoteRequest(method: .discover)
      request.cwd = "/project"
      let response = try await transport.performGit(
        request, receipt: receipt, input: Data(), onStart: {})
      return try XCTUnwrap(response.result.repositories?.first)
    }
    func request(_ binding: GitRemoteRepositoryBinding) -> GitRemoteRequest {
      var request = GitRemoteRequest(method: .run)
      request.repository = binding.token
      request.root = binding.root
      request.arguments = ["add", "--", "file"]
      request.stdoutLimit = 1024
      request.stderrLimit = 1024
      return request
    }
  }
}

/// A list that differs every time it is read.
private actor NoiseNames {
  private var reads = 0
  func next() -> [String] {
    reads += 1
    return ["read-\(reads)"]
  }
}

private actor ManagedGitWire: ServerServiceTransport {
  enum Mode {
    case normal, lostReply, unknown, newEpoch, newHelper, connectionTimeout, connectionDisconnected
    case interruptedResult, interruptedSlowRelease, githubUncertain, newHelperAfterReply
    case noGitHub, newHelperAfterCapabilities, cancelledConnectionRead, cancelledCommand
    case newHelperAfterFailedStart, helperCannotWatch, ownerWithoutWatch
  }
  struct Counts {
    var capabilities = 0
    var connectionReads = 0
    var starts = 0
    var statuses = 0
    var acquires = 0
    var releases = 0
    var chunks: [Int] = []
    var leases: [String] = []
    var maxEnvelope = 0
    var watches:
      [(root: String, repository: String, after: [UInt64], timeout: TimeInterval, noise: [String]?)] =
        []
  }
  private var mode = Mode.normal
  private var count = Counts()
  private var receipts: [String: [String: Any]] = [:]
  private var blockedRelease: CheckedContinuation<Void, Never>?
  private var releaseObserver: CheckedContinuation<Void, Never>?
  private var failNextStatus = false
  private var requestBlocked = false
  private var requestObserver: CheckedContinuation<Void, Never>?
  func setMode(_ mode: Mode) { self.mode = mode }
  func counts() -> Counts { count }

  /// Waits, with short polling, until the watch has sent `atLeast` requests.
  func watchPolls(atLeast: Int) async throws -> Int {
    for _ in 0..<2000 where count.watches.count < atLeast { try await Task.sleep(for: .milliseconds(2)) }
    return count.watches.count
  }

  func waitForBlockedRequest() async {
    if requestBlocked { return }
    await withCheckedContinuation { requestObserver = $0 }
  }

  private func blockUntilCancelled() async throws {
    requestBlocked = true
    requestObserver?.resume()
    requestObserver = nil
    try await Task.sleep(for: .seconds(60))
  }

  func waitForBlockedRelease() async {
    if blockedRelease != nil { return }
    await withCheckedContinuation { releaseObserver = $0 }
  }

  func finishBlockedRelease() {
    blockedRelease?.resume()
    blockedRelease = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    count.maxEnvelope = max(count.maxEnvelope, request.count)
    let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
    let envelope = outer["service"] as! [String: Any]
    let payload = envelope["payload"] as! [String: Any]
    let method = envelope["method"] as! String
    var result: [String: Any] = [:]
    var failure: [String: String]?
    if method == "server.info" {
      result = [
        "hostname": "host", "home": "/owner", "os": "darwin", "methods": ["ssh.git.command.start"],
      ]
    } else if method == "ssh.connections.read" {
      count.connectionReads += 1
      if mode == .cancelledConnectionRead { try await blockUntilCancelled() }
      if mode == .connectionTimeout { throw ServerServiceError.timeout }
      if mode == .connectionDisconnected { throw ServerServiceError.disconnected }
      XCTAssertEqual(payload["connectionID"] as? String, "connection")
      XCTAssertEqual(payload["generation"] as? String, "generation")
      result = [
        "resource": [
          "owner": ["serverID": "installation", "epoch": "epoch"], "connectionID": "connection",
          "generation": "generation", "terminalID": "terminal", "profileID": "profile",
          "profileRevision": 1,
        ], "state": "connected", "closed": false,
        "helper": [
          "generation": "helper-generation",
          "sessionID": mode == .newHelper ? "replacement" : "session", "state": "ready",
          "capabilities": ["control", "remote_tool.ingress", "filesystem.transport"],
        ],
      ]
    } else {
      XCTAssertTrue(method.hasPrefix("ssh.git."))
      XCTAssertEqual(payload["connectionID"] as? String, "connection")
      XCTAssertEqual(payload["generation"] as? String, "generation")
      XCTAssertEqual(payload["sessionID"] as? String, "session")
      let operation = payload["operation"] as! [String: Any]
      switch method {
      case "ssh.git.capabilities":
        count.capabilities += 1
        result = [
          "capabilities": mode == .noGitHub ? ["git.transport"] : ["git.transport", "github.http"]
        ]
        if mode == .newHelperAfterCapabilities { mode = .newHelper }
      case "ssh.git.lease.acquire":
        // The server refuses a request with a field it does not know.
        XCTAssertNil(operation["purpose"])
        count.acquires += 1
        result = ["lease": "lease"]
      case "ssh.git.lease.renew": result = ["lease": "lease"]
      case "ssh.git.lease.release":
        count.releases += 1
        if mode == .interruptedSlowRelease && count.releases == 1 {
          await withCheckedContinuation {
            blockedRelease = $0
            releaseObserver?.resume()
            releaseObserver = nil
          }
        }
      case "ssh.git.command.input":
        count.chunks.append(Data(base64Encoded: operation["data"] as! String)!.count)
      case "ssh.git.command.start":
        let command = operation["request"] as! [String: Any]
        let discovery = command["method"] as? String == "git.discover"
        let github = (command["method"] as? String)?.hasPrefix("github.") == true
        var value: [String: Any] = [
          "exitCode": 0, "didStart": true, "timedOut": false, "cancelled": false,
          "stdoutTruncated": false, "stderrTruncated": false,
        ]
        if discovery {
          value["repositories"] = [["root": "/project", "token": "repository"]]
        } else {
          count.starts += 1
          count.leases.append(operation["lease"] as? String ?? "")
        }
        if github { value["context"] = "github-context" }
        if !discovery && !github && (mode == .interruptedResult || mode == .interruptedSlowRelease)
        {
          value["code"] = "interrupted"
          value["exitCode"] = 1
        }
        if github && mode == .githubUncertain { value["outcome"] = "uncertain" }
        if !discovery && mode == .newHelperAfterReply { mode = .newHelper }

        result = [
          "state": "completed", "dispatched": true, "didStart": true, "result": value,
          "stdoutBytes": discovery || github ? 0 : 6, "stderrBytes": 0, "dataBytes": 0,
        ]
        receipts[operation["id"] as! String] = result
        if !discovery && mode == .cancelledCommand { try await blockUntilCancelled() }
        if !discovery && (mode == .lostReply || mode == .unknown) {
          throw ServerServiceError.disconnected
        }
        if !discovery && mode == .newHelperAfterFailedStart {
          mode = .newHelper
          failNextStatus = true
          throw ServerServiceError.disconnected
        }
      case "ssh.git.command.status":
        count.statuses += 1
        if failNextStatus {
          failNextStatus = false
          throw ServerServiceError.disconnected
        }
        if mode == .unknown {
          failure = ["code": "unknown_operation", "message": "unknown"]
        } else {
          result = receipts[operation["id"] as! String]!
        }
      case "ssh.git.watch":
        count.watches.append(
          (
            operation["root"] as! String, operation["repository"] as! String,
            operation["after"] as! [UInt64], timeout, operation["noise"] as? [String]
          ))
        if mode == .ownerWithoutWatch { failure = ["code": "unsupported_method", "message": "no"] }
        result = [
          "after": [1], "changed": false, "droppedDetail": false, "roles": [String](),
          "watching": mode != .helperCannotWatch,
        ]
      case "ssh.git.command.page": result = ["data": Data("output".utf8).base64EncodedString()]
      case "ssh.git.command.ack", "ssh.git.command.cancel": break
      default: throw ServerServiceError.unsupported
      }
    }
    var reply: [String: Any] = [
      "version": 1, "id": envelope["id"]!, "revision": 0,
      "identity": [
        "serverID": "installation", "epoch": mode == .newEpoch ? "replacement" : "epoch",
      ],
    ]
    if let failure { reply["error"] = failure } else { reply["result"] = result }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
