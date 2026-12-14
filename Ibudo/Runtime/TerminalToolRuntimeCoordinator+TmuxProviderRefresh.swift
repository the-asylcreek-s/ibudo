import Foundation
import IbudoCore
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime

private final class TmuxProviderRefreshResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValue: TmuxTerminalContextProviderSnapshot?

  var value: TmuxTerminalContextProviderSnapshot? {
    lock.lock()
    defer { lock.unlock() }
    return storedValue
  }

  func set(_ value: TmuxTerminalContextProviderSnapshot) {
    lock.lock()
    storedValue = value
    lock.unlock()
  }
}

extension TerminalToolRuntimeCoordinator {
  func refreshTmuxProvider(
    paneID: PaneContentID,
    paneKind: PaneKind,
    previousProvider: TmuxTerminalContextProviderSnapshot,
    preferredClientTarget: String?,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot? {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return nil
    }
    let request = TmuxContextRefreshRequest(
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      paneKind: paneKind,
      hint: terminalContextProviders.tmuxIdentityHint(for: paneID),
      preferredClientTarget: preferredClientTarget,
      previousProvider: previousProvider,
      now: now
    )
    let resultBox = TmuxProviderRefreshResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let provider = tmuxContextProvider
    Task.detached(priority: .userInitiated) {
      let refreshedProvider = await provider.refresh(request)
      resultBox.set(refreshedProvider)
      semaphore.signal()
    }
    guard tmuxProviderRefreshWait(semaphore, tmuxContextProvider.timeout) else {
      return nil
    }
    guard let refreshedProvider = resultBox.value else {
      return nil
    }
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return nil
    }
    let normalizedProvider = refreshedProvider.normalizedActivePaneProvider()
    recordTmuxTerminalContextProvider(normalizedProvider, for: paneID)
    return normalizedProvider
  }

  /// Refreshes the tmux provider asynchronously off the main actor without blocking on a semaphore.
  func refreshTmuxProviderAsync(
    paneID: PaneContentID,
    paneKind: PaneKind,
    previousProvider: TmuxTerminalContextProviderSnapshot,
    preferredClientTarget: String?,
    now: Date
  ) async -> TmuxTerminalContextProviderSnapshot? {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return nil
    }
    let request = TmuxContextRefreshRequest(
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      paneKind: paneKind,
      hint: terminalContextProviders.tmuxIdentityHint(for: paneID),
      preferredClientTarget: preferredClientTarget,
      previousProvider: previousProvider,
      now: now
    )
    let provider = tmuxContextProvider
    let refreshedProvider = await Task.detached(priority: .userInitiated) {
      await provider.refresh(request)
    }.value
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return nil
    }
    let normalizedProvider = refreshedProvider.normalizedActivePaneProvider()
    recordTmuxTerminalContextProvider(normalizedProvider, for: paneID)
    return normalizedProvider
  }
}
