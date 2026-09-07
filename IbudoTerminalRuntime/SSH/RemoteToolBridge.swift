import Foundation
import IbudoCore

public struct RemoteToolBridge: Sendable {
  public let address: RemoteToolSessionAddress
  public private(set) var snapshot: RemoteToolProviderSnapshot?
  private var revision: UInt64 = 0

  public init(address: RemoteToolSessionAddress) {
    self.address = address
    snapshot = RemoteToolProviderSnapshot(
      address: address, revision: 0, registrations: [], receivedAt: Date()
    )
  }

  public mutating func accept(_ payload: Data, now: Date = Date()) throws {
    guard RemoteToolSnapshotWireValidation.accepts(payload),
      let event = try? JSONDecoder().decode(RemoteToolSnapshotEvent.self, from: payload),
      event.method == "tool.snapshot", event.address == address,
      event.revision > revision, event.registrations.count <= 32,
      Set(event.registrations.map(\.registrationID)).count == event.registrations.count,
      Set(event.registrations.map(\.address)).count == event.registrations.count,
      event.registrations.allSatisfy(validRegistration)
    else {
      throw RemoteToolBridgeError.invalidSnapshot
    }
    revision = event.revision
    snapshot = RemoteToolProviderSnapshot(
      address: address, revision: revision, registrations: event.registrations, receivedAt: now
    )
  }

  internal func rejectionDiagnostic(for payload: Data) -> RemoteToolBridgeDiagnosticReason {
    guard RemoteToolSnapshotWireValidation.accepts(payload),
      let event = try? JSONDecoder().decode(RemoteToolSnapshotEvent.self, from: payload),
      event.method == "tool.snapshot"
    else { return .malformedSnapshot }
    return event.address != address || event.revision <= revision
      ? .staleSnapshot : .malformedSnapshot
  }

  public mutating func invalidate() {
    snapshot = nil
  }

  public func validate(_ request: RemoteToolActionRequest, now: Date = Date()) throws {
    guard let snapshot, snapshot.isFresh(at: now), request.address.session == address,
      let registration = snapshot.registrations.first(where: {
        $0.address == request.address && $0.registrationID == request.registrationID
          && $0.registrationGeneration == request.registrationGeneration
          && $0.capabilityID == request.capabilityID
      })
    else {
      throw RemoteToolBridgeError.staleRegistration
    }
    switch request.method {
    case .selectTmux:
      guard registration.address.toolKind == .tmux,
        registration.capabilities.contains("tmux.select"),
        request.absoluteRemotePath == nil, request.openMode == nil,
        let kind = request.targetKind, let id = request.targetID,
        registration.tmux?.targets.contains(where: { $0.kind == kind && $0.id == id }) == true
      else { throw RemoteToolBridgeError.unsupportedAction }
    case .openNvim:
      guard registration.address.toolKind == .nvim,
        registration.capabilities.contains("nvim.open"),
        request.targetKind == nil, request.targetID == nil,
        let path = request.absoluteRemotePath, Self.validPath(path), path != "/",
        path == registration.currentFile || registration.buffers.contains(path)
      else { throw RemoteToolBridgeError.unsupportedAction }
    }
  }

  private func validRegistration(_ registration: RemoteToolRegistration) -> Bool {
    guard registration.address.session == address,
      Self.validIdentifier(registration.address.toolInstanceID),
      registration.address.toolGeneration > 0,
      Self.validIdentifier(registration.registrationID), registration.registrationGeneration > 0,
      Self.validIdentifier(registration.capabilityID),
      registration.cwd.map(Self.validPath) ?? true,
      registration.currentFile.map({ $0 != "/" && Self.validPath($0) }) ?? true,
      registration.buffers.count <= 16,
      registration.buffers.allSatisfy({ $0 != "/" && Self.validPath($0) }),
      registration.tmuxPaneID.map(Self.validIdentifier) ?? true,
      registration.capabilities.count <= 1
    else { return false }
    switch registration.address.toolKind {
    case .tmux:
      guard let tmux = registration.tmux, registration.currentFile == nil,
        registration.buffers.isEmpty,
        registration.capabilities.allSatisfy({ $0 == "tmux.select" }),
        [tmux.serverID, tmux.sessionID, tmux.windowID, tmux.paneID].allSatisfy(
          Self.validIdentifier),
        tmux.targets.count <= 64,
        tmux.targets.allSatisfy({
          Self.validIdentifier($0.id) && Self.validName($0.name)
            && ($0.subtitle.map(Self.validName) ?? true)
        })
      else { return false }
    case .nvim:
      guard registration.tmux == nil,
        registration.capabilities.allSatisfy({ $0 == "nvim.open" })
      else { return false }
    }
    return true
  }

  private static func validIdentifier(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256
      && !value.unicodeScalars.contains {
        CharacterSet.controlCharacters.contains($0)
      }
  }

  private static func validName(_ value: String) -> Bool {
    value.utf8.count <= 256
      && !value.unicodeScalars.contains {
        CharacterSet.controlCharacters.contains($0)
      }
  }

  private static func validPath(_ value: String) -> Bool {
    value.hasPrefix("/") && !value.hasPrefix("//") && value.utf8.count <= 4096
      && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
      && !value.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
  }
}
