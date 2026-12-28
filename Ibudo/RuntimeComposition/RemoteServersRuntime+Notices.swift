import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices

extension RemoteServersRuntime {
  func setEnabled(_ enabled: Bool, id: UUID) async throws {
    guard let identity else { throw ServerServiceError.disconnected }
    guard let notices, let name = snapshot?.servers.first(where: { $0.id == id })?.displayName
    else { return try await service.setEnabled(enabled, id: id, identity: identity) }
    // One ID per server: the latest toggle takes over the ring of an earlier one.
    var notice = BellNotice(
      id: "server-\(id.uuidString)", subject: id,
      title: enabled ? "Connecting to \(name)…" : "Turning off \(name)…", place: name,
      open: showServerSettings)
    connectingNotices[id] = nil
    notices.begin(notice)
    do {
      try await service.setEnabled(enabled, id: id, identity: identity)
      if enabled {
        // An earlier listing may predate the request. The server is connecting before it replies.
        // Without this one, the next listing the app receives ends the notice.
        let listing = try? await service.list()
        connectingNotices[id] = (notice, false)
        if let listing { apply(listing.value, identity: listing.cursor.identity) }
        return
      }
    } catch {
      notices.drop(notice.id)
      throw error
    }
    notice.title = "Turned off \(name)"
    // Not awaited: a first-run permission prompt must not hold the switch.
    Task { [notice] in await notices.announce(notice, .done) }
  }

  /// Ends the notice of each server turned on, once its status says how that went.
  func settleConnectionNotices() {
    guard let notices else { return }
    for (id, (notice, hasFailed)) in connectingNotices {
      let row = snapshot?.servers.first { $0.id == id }
      let status = workspaceSections.first { $0.id == row?.installationID }?.status
      if status == .connecting || status == .loading { continue }
      guard let row, let status, status != .off else {
        connectingNotices[id] = nil
        if !hasFailed { notices.drop(notice.id) }
        continue
      }
      var ended = notice
      if status == .connected {
        connectingNotices[id] = nil
        ended.title = "Connected to \(row.displayName)"
      } else {
        // The server keeps trying. Once it gets through, "Connected" replaces this failure.
        if hasFailed { continue }
        connectingNotices[id] = (notice, true)
        ended.title = "Could not connect to \(row.displayName)"
        ended.detail = explanation(for: row).map { "\($0.message) \($0.fix)" }
      }
      Task { [ended] in await notices.announce(ended, status == .connected ? .done : .failed) }
    }
  }
}
