import AppKit
import SystemConfiguration

/// Calls `onRecover` when this Mac wakes or its network changes, since remote connections may have died.
@MainActor
final class NetworkRecoveryWatch {
  private let onRecover: @MainActor () -> Void
  private var wakeObserver: NSObjectProtocol?
  private var store: SCDynamicStore?

  init(onRecover: @escaping @MainActor () -> Void) {
    self.onRecover = onRecover
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { onRecover() }
    }
    var context = SCDynamicStoreContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil, release: nil, copyDescription: nil)
    store = SCDynamicStoreCreate(
      nil, "ibudo.network-recovery" as CFString,
      { _, _, info in
        guard let info else { return }
        let watch = Unmanaged<NetworkRecoveryWatch>.fromOpaque(info).takeUnretainedValue()
        MainActor.assumeIsolated { watch.onRecover() }
      }, &context)
    guard let store else { return }
    // Not NWPathMonitor: it leaves out the tunnels of VPNs that carry only some addresses.
    SCDynamicStoreSetNotificationKeys(
      store, nil, ["State:/Network/Interface/.*/IPv4"] as CFArray)
    SCDynamicStoreSetDispatchQueue(store, .main)
  }

  isolated deinit { cancel() }

  func cancel() {
    if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    store = nil
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
  }
}
