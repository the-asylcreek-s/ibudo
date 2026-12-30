import AppKit
import Foundation
import IbudoCore
import IbudoServices
import Observation

/// What Settings shows about letting other devices in to this Mac.
@MainActor @Observable
final class NetworkAccessRuntime {
  struct Pairing {
    enum Step {
      case starting
      case code(NetworkPairingCode)
      /// Cancelled, or used up by wrong tries.
      case used
      case expired
      case failed(String)
    }

    let id = UUID()
    /// Each device's `addedAt` when the code was last seen unused. A Mac that connects over SSH
    /// is added without the code.
    var known: [String: String] = [:]
    var step = Step.starting
    var pickedAddress: String?
    /// Reads started up to this one may have been answered before the code existed.
    var readsAtCode = 0
  }

  private let service: NetworkAccessService
  private let pasteboard: NSPasteboard
  private(set) var state: NetworkAccessState?
  /// Whether the server is from before network connections. False until it has answered.
  private(set) var isUnsupported = false
  private var identity: ServerIdentity?
  private var pendingEnabled: Bool?
  private var saveFailure: String?
  var removalFailure: String?
  private(set) var pairing: Pairing?
  @ObservationIgnored private var reads = 0
  @ObservationIgnored var now: () -> Date = { Date() }

  init(client: ServerServiceClient, pasteboard: NSPasteboard) {
    service = NetworkAccessService(client: client)
    self.pasteboard = pasteboard
  }

  var isEnabled: Bool { pendingEnabled ?? state?.enabled ?? false }
  var isSaving: Bool { pendingEnabled != nil }

  var switchFailure: String? {
    if let saveFailure { return saveFailure }
    guard let state, let error = state.error else { return nil }
    return error == "port_in_use" ? Self.portInUse(state.port) : Self.saveFailure(enabling: true)
  }

  /// Runs while the page is up. A server without network connections leaves `state` empty.
  func observe() async {
    saveFailure = nil
    while !Task.isCancelled {
      do {
        reads += 1
        let read = reads
        guard let reading = try await service.read() else {
          state = nil
          isUnsupported = true
          return
        }
        try Task.checkCancellation()
        apply(reading, read: read)
        // Read again even when the wait ran out, as the server does not report a changed address.
        _ = try await service.waitForChanges(after: reading.cursor)
      } catch {
        guard !Task.isCancelled else { return }
        do {
          try await Task.sleep(for: RemoteServersRuntime.retryDelayForTesting ?? .seconds(1))
        } catch { return }
      }
    }
  }

  private func apply(_ reading: ServerServiceResult<NetworkAccessState>, read: Int) {
    let state = reading.value
    self.state = state
    isUnsupported = false
    identity = reading.cursor.identity
    if pendingEnabled == state.enabled { pendingEnabled = nil }

    guard let pairing, case .code(let code) = pairing.step, read > pairing.readsAtCode else {
      return
    }
    let devices = Self.addedAt(state.devices)
    if state.pairing != nil {
      self.pairing?.known = devices
    } else if Self.hasPaired(known: pairing.known, devices: devices) {
      self.pairing = nil
    } else {
      self.pairing?.step = secondsLeft(for: code) == nil ? .expired : .used
    }
  }

  /// A code that is gone paired a device if one is new, or has paired again.
  nonisolated static func hasPaired(known: [String: String], devices: [String: String]) -> Bool {
    devices.contains { known[$0.key] != $0.value }
  }

  private static func addedAt(_ devices: [PairedDevice]) -> [String: String] {
    Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0.addedAt) })
  }

  func setEnabled(_ enabled: Bool) {
    guard pendingEnabled == nil, let identity else { return }
    pendingEnabled = enabled
    saveFailure = nil
    Task {
      do { try await service.setEnabled(enabled, identity: identity) } catch {
        pendingEnabled = nil
        saveFailure = Self.saveFailure(enabling: enabled)
      }
    }
  }

  func remove(_ device: PairedDevice) {
    guard let identity else { return }
    Task {
      do { try await service.removeDevice(device.id, identity: identity) } catch {
        removalFailure = "ibùdó could not remove \(device.name). Try again."
      }
    }
  }

  func openPairing() {
    guard state != nil else { return }
    pairing = Pairing()
    requestCode()
  }

  func requestCode() {
    guard let identity, let state, let id = pairing?.id else { return }
    pairing?.step = .starting
    pairing?.known = Self.addedAt(state.devices)
    Task {
      do {
        let code = try await service.startPairing(identity: identity)
        // The sheet was closed while the code was being made.
        guard pairing != nil else { return cancelCode() }
        // It was opened again since, and has asked for its own code.
        guard pairing?.id == id else { return }
        pairing?.step = .code(code)
        pairing?.readsAtCode = reads
      } catch {
        guard pairing?.id == id else { return }
        pairing?.step = .failed(pairingFailure(error))
      }
    }
  }

  func closePairing() {
    guard let step = pairing?.step else { return }
    pairing = nil
    switch step {
    case .starting, .code: cancelCode()
    case .used, .expired, .failed: break
    }
  }

  private func cancelCode() {
    guard let identity else { return }
    // A code that could not be cancelled still expires by itself.
    Task { try? await service.cancelPairing(identity: identity) }
  }

  func pickAddress(_ address: String) { pairing?.pickedAddress = address }

  /// The address picked in the sheet, else the one the server chose, while this Mac still has it.
  func address(for code: NetworkPairingCode) -> String {
    let listed = state?.addresses.map(\.address) ?? []
    return [pairing?.pickedAddress, code.address].compactMap { $0 }.first(where: listed.contains)
      ?? listed.first ?? code.address
  }

  /// The link is only for pasting into the address field on the other Mac.
  func copyLink() {
    guard case .code(let code) = pairing?.step else { return }
    var link = URLComponents()
    link.scheme = "ibudo"
    link.host = "pair"
    link.queryItems = [
      URLQueryItem(name: "address", value: address(for: code)),
      URLQueryItem(name: "code", value: code.code),
    ]
    guard let text = link.string else { return }
    _ = pasteboard.replaceContents(withText: text)
  }

  /// Whole seconds until the code stops working. Nil once it has.
  func secondsLeft(for code: NetworkPairingCode) -> Int? {
    guard let expiry = ISO8601Timestamp.date(from: code.expiresAt) else { return nil }
    let seconds = Int(expiry.timeIntervalSince(now()).rounded(.up))
    return seconds > 0 ? seconds : nil
  }

  func summary(of device: PairedDevice) -> String {
    if device.connected {
      return ["Connected", device.route?.title].compactMap { $0 }.joined(separator: " · ")
    }
    guard let lastSeen = device.lastSeenAt.flatMap(ISO8601Timestamp.date(from:)) else {
      return "Not connected yet"
    }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    let now = now()
    // The formatter calls the present "in 0 seconds".
    return "Last seen "
      + formatter.localizedString(for: min(lastSeen, now - 1), relativeTo: now)
  }

  private func pairingFailure(_ error: Error) -> String {
    if case ServerServiceError.remote(let code, _) = error {
      if code == "network_off" { return "Allow connections over the network is off." }
      if code == "port_in_use", let state { return Self.portInUse(state.port) }
    }
    return "ibùdó could not make a code. Try again."
  }

  private static func portInUse(_ port: Int) -> String { "Another app is using port \(port)." }

  private static func saveFailure(enabling: Bool) -> String {
    "ibùdó could not turn this \(enabling ? "on" : "off"). Try again."
  }
}
