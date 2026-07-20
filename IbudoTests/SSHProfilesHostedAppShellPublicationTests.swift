import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

@MainActor
final class SSHProfilesHostedAppShellPublicationTests: XCTestCase {
  private static var hostedWindow: NSWindow?

  func testMountedAppShellRendersDatabaseAndPanePublicationsUntilObservationIsCancelled()
    async throws
  {
    let profileID = UUID()
    let initialProfile = try Self.profile(id: profileID, name: "Initial")
    let updatedProfile = try Self.profile(id: profileID, name: "Updated")
    let loader = SSHProfilesHostedProfileLoader([.valid(initialProfile)])
    let store = SSHProfileRuntimeStore(loadProfiles: loader.load)
    store.refresh()
    await store.waitForPendingLoadForTesting()
    let invalidationState = SSHProfilesRuntimeInvalidationState()
    let observation = SSHProfileRuntimeViewObservation(
      store: store,
      invalidationState: invalidationState
    )
    let probe = SSHProfilesHostedProfileInputProbe()
    let shell = AppShellView(
      currentActionContext: { ActionContextSnapshot() },
      rightSidebarState: {
        RightSidebarPresentationState(activeMode: .ssh, isVisible: true)
      },
      sshProfilesSnapshot: {
        probe.recordSnapshot(store.snapshot)
      },
      sshProfilesProjection: {
        probe.recordProjection(store.panelProjection)
      },
      sshProfilesInvalidationState: invalidationState,
      sshProfilesPanelState: SSHProfilesPanelState(),
      showsWorkspaceTabStrip: false,
      rightSidebarMaximumWidthBudget: 400
    )
    let host = NSHostingView(rootView: shell)
    host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 650)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 1_000, height: 650),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    Self.hostedWindow = window

    try await Self.waitForHostedUpdate(host) {
      probe.lastProfileName == "Initial" && probe.projectionReads > 0
    }
    let initialFingerprint = try Self.sidebarFingerprint(host)
    XCTAssertNotEqual(initialFingerprint, 0)

    let paneReadBaseline = probe.projectionReads
    let loadBaseline = loader.callCount
    store.publishPaneProjection([
      .profile(profileID: profileID, processState: .running)
    ])
    try await Self.waitForHostedUpdate(host) {
      probe.projectionReads > paneReadBaseline && probe.lastRunningCount == 1
    }
    let runningFingerprint = try Self.sidebarFingerprint(host)
    XCTAssertNotEqual(runningFingerprint, initialFingerprint)
    XCTAssertEqual(loader.callCount, loadBaseline)

    loader.results = [.valid(updatedProfile)]
    let databaseReadBaseline = probe.projectionReads
    store.refresh()
    await store.waitForPendingLoadForTesting()
    try await Self.waitForHostedUpdate(host) {
      probe.projectionReads > databaseReadBaseline && probe.lastProfileName == "Updated"
    }
    let updatedFingerprint = try Self.sidebarFingerprint(host)
    XCTAssertNotEqual(updatedFingerprint, runningFingerprint)

    observation.cancel()
    let readsAfterUpdate = probe.totalReads
    store.publishPaneProjection([])
    try await Self.settle(host)
    XCTAssertEqual(probe.totalReads, readsAfterUpdate)
    XCTAssertEqual(probe.lastProfileName, "Updated")
    XCTAssertEqual(probe.lastRunningCount, 1)
    XCTAssertEqual(try Self.sidebarFingerprint(host), updatedFingerprint)
  }

  private static func waitForHostedUpdate(
    _ host: NSView,
    condition: @escaping @MainActor () -> Bool
  ) async throws {
    for _ in 0..<50 {
      host.layoutSubtreeIfNeeded()
      if condition() { return }
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Mounted AppShell did not render the updated SSH profile projection")
    throw SSHProfilesHostedAppShellFailure.updateTimeout
  }

  private static func settle(_ host: NSView) async throws {
    for _ in 0..<10 {
      host.layoutSubtreeIfNeeded()
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private static func sidebarFingerprint(_ host: NSView) throws -> UInt64 {
    let sidebarBounds = NSRect(
      x: host.bounds.maxX - 400,
      y: host.bounds.minY,
      width: 400,
      height: host.bounds.height
    )
    let representation = try XCTUnwrap(
      host.bitmapImageRepForCachingDisplay(in: sidebarBounds)
    )
    host.cacheDisplay(in: sidebarBounds, to: representation)
    let bytes = try XCTUnwrap(representation.bitmapData)
    let count = representation.bytesPerRow * representation.pixelsHigh
    return UnsafeBufferPointer(start: bytes, count: count).reduce(1_469_598_103_934_665_603) {
      ($0 ^ UInt64($1)) &* 1_099_511_628_211
    }
  }

  private static func profile(id: UUID, name: String) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      displayName: name,
      address: "hosted-publication.example.com",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}

private enum SSHProfilesHostedAppShellFailure: Error {
  case updateTimeout
}

@MainActor
private final class SSHProfilesHostedProfileInputProbe {
  private(set) var snapshotReads = 0
  private(set) var projectionReads = 0
  private(set) var lastProjection: SSHProfilesPanelProjection?

  var totalReads: Int { snapshotReads + projectionReads }
  var lastProfileName: String? {
    lastProjection?.validRows.first?.profile.displayName
  }
  var lastRunningCount: UInt? {
    lastProjection?.validRows.first?.processCounts.running
  }

  func recordSnapshot(_ snapshot: SSHProfilesRuntimeSnapshot) -> SSHProfilesRuntimeSnapshot {
    snapshotReads += 1
    return snapshot
  }

  func recordProjection(_ projection: SSHProfilesPanelProjection?) -> SSHProfilesPanelProjection? {
    projectionReads += 1
    lastProjection = projection
    return projection
  }
}

private final class SSHProfilesHostedProfileLoader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResults: [SSHProfileReadResult]
  private var calls = 0

  init(_ results: [SSHProfileReadResult]) {
    storedResults = results
  }

  var results: [SSHProfileReadResult] {
    get { lock.withLock { storedResults } }
    set { lock.withLock { storedResults = newValue } }
  }

  var callCount: Int { lock.withLock { calls } }

  func load() -> [SSHProfileReadResult] {
    lock.withLock {
      calls += 1
      return storedResults
    }
  }
}
