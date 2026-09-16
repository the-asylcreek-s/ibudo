import AppKit
import IbudoCore

@testable import IbudoTerminalRuntime

private enum SSHRemoteCWDPrimaryReadDelayError: Error {
  case didNotBlock
}

actor SSHRemoteCWDPrimaryReadDelay {
  let delay: Duration
  private var armed = false
  private var blocking = false
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  private(set) var didDelay = false
  private(set) var isBlocked = false

  init(delay: Duration) {
    self.delay = delay
  }

  func arm() {
    armed = true
  }

  func blockNextRead() {
    blocking = true
    armed = true
  }

  func release() {
    blocking = false
    let continuations = waiters.values
    waiters.removeAll()
    for continuation in continuations { continuation.resume() }
  }

  func waitUntilBlocked() async throws {
    for _ in 0..<500 {
      if isBlocked { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHRemoteCWDPrimaryReadDelayError.didNotBlock
  }

  func beforeRead() async throws {
    guard armed else { return }
    armed = false
    didDelay = true
    isBlocked = blocking
    if blocking {
      let id = UUID()
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          if blocking {
            waiters[id] = continuation
          } else {
            continuation.resume()
          }
        }
      } onCancel: {
        Task { await self.cancelWaiter(id) }
      }
    }
    isBlocked = false
    try Task.checkCancellation()
    try await Task.sleep(for: delay)
  }

  private func cancelWaiter(_ id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }
}

@MainActor
final class SSHRemoteCWDCapturingTerminalAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter, TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter
{
  private(set) var request: SSHTerminalLaunchRequest?
  private(set) var process: SSHRemoteCWDInteractiveProcess?
  private(set) var launchError: Error?
  private let executablePath: String
  private let didPrepare: (PaneContentID, SSHRemoteCWDInteractiveProcess) -> Void

  init(
    executablePath: String = "/usr/bin/ssh",
    didPrepare: @escaping (PaneContentID, SSHRemoteCWDInteractiveProcess) -> Void = { _, _ in }
  ) {
    self.executablePath = executablePath
    self.didPrepare = didPrepare
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    self.request = request
    do {
      let started = try SSHRemoteCWDInteractiveProcess(
        request: request, executablePath: executablePath)
      process = started
      didPrepare(request.paneContentID, started)
    } catch {
      launchError = error
      return .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    }
    return .prepared(request.paneContentID, state: .pendingSurface)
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
  func preflightClose(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func terminateChild(_: PaneContentID) { process?.close() }
  func destroy(_: PaneContentID) {
    process?.close()
    process = nil
  }
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
