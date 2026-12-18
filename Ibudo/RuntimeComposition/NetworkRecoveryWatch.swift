import AppKit
import Network
import os

/// Calls `onRecover` when this Mac wakes or its network comes back, since remote tunnels may have died.
@MainActor
final class NetworkRecoveryWatch {
  private let monitor = NWPathMonitor()
  private var wakeObserver: NSObjectProtocol?

  init(onRecover: @escaping @MainActor () -> Void) {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { onRecover() }
    }
    let wasSatisfied = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    monitor.pathUpdateHandler = { path in
      let satisfied = path.status == .satisfied
      let previous = wasSatisfied.withLock { state in
        defer { state = satisfied }
        return state
      }
      // The first callback only records where the network stands.
      guard previous == false, satisfied else { return }
      Task { @MainActor in onRecover() }
    }
    monitor.start(queue: DispatchQueue(label: "com.ibudo.network-recovery"))
  }

  func cancel() {
    monitor.cancel()
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
  }
}
