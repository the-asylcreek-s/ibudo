import Foundation
import IbudoCore
import os

struct TerminalListEntry: Sendable {
  let pid: Int
  let exited: Bool
  let busy: Bool?
}

struct DetachedListWaiter {
  fileprivate let onCancel: @MainActor () -> Void

  /// Drops this caller only. Other callers of the same request still get the reply.
  @MainActor func cancel() { onCancel() }
}

/// One detached `list` request per server connection, shared by every pane that asks while it is
/// still unsent. A reply to a request written before a caller's own attach events could carry an older
/// `busy` than those events, so a caller never joins a request that was already written.
@MainActor
final class DetachedTerminalList {
  typealias Reply = Result<[String: TerminalListEntry], any Error>

  @MainActor
  private final class Flight {
    var waiters: [UUID: @MainActor (Reply) -> Void] = [:]
    var task: Task<Void, Never>?
    var probe: LocalServerConnection?
    var finished = false
  }

  private var open: Flight?

  nonisolated init() {}

  /// A flight opens in a main-actor hop, so callers in the same turn (a restore loop) join it.
  func request(
    via connection: ServerConnection, timeout: TimeInterval,
    deliver: @escaping @MainActor (Reply) -> Void
  ) -> DetachedListWaiter {
    let flight: Flight
    if let open {
      flight = open
    } else {
      flight = Flight()
      open = flight
      flight.task = Task { @MainActor [weak self] in
        await self?.run(flight, via: connection, timeout: timeout)
      }
    }
    let id = UUID()
    flight.waiters[id] = deliver
    return DetachedListWaiter { [weak self, weak flight] in
      guard let self, let flight else { return }
      cancel(id, in: flight)
    }
  }

  private func run(_ flight: Flight, via connection: ServerConnection, timeout: TimeInterval) async {
    let probe: LocalServerConnection
    do {
      probe = try await connection.openDetachedStream()
    } catch {
      finish(flight, .failure(error))
      return
    }
    guard !flight.finished else {
      probe.stop()
      return
    }
    flight.probe = probe
    // Both callbacks run on the probe's reader thread, so the flag is set before `ended` reads it and
    // a reply is never overtaken by the disconnect its own `stop()` causes.
    let replied = OSAllocatedUnfairLock(initialState: false)
    // A detached probe never starts a helper or attaches a terminal.
    probe.start(
      receive: { [weak self] line in
        let first = replied.withLock { done in
          defer { done = true }
          return !done
        }
        guard first else { return }
        probe.stop()
        let reply = parseTerminalList(line)
        Task { @MainActor in self?.finish(flight, reply.mapError { $0 }) }
      },
      ended: { [weak self] in
        guard !replied.withLock({ $0 }) else { return }
        Task { @MainActor in self?.finish(flight, .failure(ServerServiceError.disconnected)) }
      })
    // From here on, a new caller needs a request of its own.
    if open === flight { open = nil }
    probe.send(["op": "list"])
    // A forwarded peer that accepts `list` and never answers must not keep the socket and its
    // reader. The local server may answer late under load, and its reply still counts.
    if !connection.isLocal {
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { probe.stop() }
    }
  }

  private func finish(_ flight: Flight, _ reply: Reply) {
    guard !flight.finished else { return }
    flight.finished = true
    if open === flight { open = nil }
    flight.probe?.stop()
    let waiters = flight.waiters.values
    flight.waiters = [:]
    for deliver in waiters { deliver(reply) }
  }

  private func cancel(_ id: UUID, in flight: Flight) {
    guard !flight.finished, flight.waiters.removeValue(forKey: id) != nil,
      flight.waiters.isEmpty
    else { return }
    flight.finished = true
    if open === flight { open = nil }
    flight.task?.cancel()
    flight.probe?.stop()
  }
}

private func parseTerminalList(_ line: Data) -> Result<[String: TerminalListEntry], ServerServiceError> {
  guard let reply = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
    reply["type"] as? String == "list"
  else { return .failure(.invalidResponse) }
  // The server omits an empty `terminals` list.
  let terminals = reply["terminals"] as? [[String: Any]] ?? []
  var entries: [String: TerminalListEntry] = [:]
  for terminal in terminals {
    guard let id = terminal["terminalID"] as? String else { continue }
    entries[id] = TerminalListEntry(
      pid: terminal["pid"] as? Int ?? 0, exited: terminal["exited"] as? Bool == true,
      busy: terminal["busy"] as? Bool)
  }
  return .success(entries)
}
