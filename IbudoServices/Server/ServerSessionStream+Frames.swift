import Foundation
import IbudoCore

public enum ServerSessionEvent: Sendable {
  case snapshot(Snapshot)
  case batch(Batch)
  case metadata(ServerSessionMetadata)

  public struct Snapshot: Sendable {
    public let identity: ServerIdentity
    public let cause: String
    public let sequence: UInt64
    public let sessionRevision: String
    public let lineage: ServerSessionService.Lineage
    public let rows: ServerSessionSnapshot
    public let resetTerminals: [String]
    public let terminalMetadata: [String: ServerSessionService.TerminalMetadata]
    public let programStatus: [String: [ProgramStatusRecord]]

    public var metadata: ServerSessionMetadata {
      ServerSessionMetadata(terminal: terminalMetadata, programStatus: programStatus)
    }
  }

  public struct Batch: Sendable {
    public let sequence: UInt64
    public let sessionRevision: String
    public let upserts: ServerSessionSnapshot
    public let deletes: [Delete]
    /// Set by the server when a tool opens a pane: a device whose keyboard is on `sourcePaneID`
    /// brings `paneID` forward. A batch with a reveal can carry no rows.
    public let reveal: Reveal?

    public init(
      sequence: UInt64, sessionRevision: String, upserts: ServerSessionSnapshot,
      deletes: [Delete], reveal: Reveal? = nil
    ) {
      self.sequence = sequence
      self.sessionRevision = sessionRevision
      self.upserts = upserts
      self.deletes = deletes
      self.reveal = reveal
    }
  }

  public struct Reveal: Decodable, Equatable, Sendable {
    public let paneID: String
    public let sourcePaneID: String

    public init(paneID: String, sourcePaneID: String) {
      self.paneID = paneID
      self.sourcePaneID = sourcePaneID
    }
  }

  public struct Delete: Decodable, Sendable {
    public let table: Table
    public let id: String
  }

  public enum Table: String, Decodable, Sendable {
    case windows, workspaces, workspaceTabs, paneTabs, layouts
  }
}

extension ServerSessionStream {
  enum Frame {
    case service(id: String)
    case event(ServerSessionEvent)
    case ignored
  }

  struct RemoteError: Decodable {
    let code: String
    let message: String
    let phase: String?
  }

  struct Reply: Decodable {
    let service: Response
  }

  struct Response: Decodable {
    struct Result: Decodable { let mode: String }
    let version: Int
    let id: String
    let identity: ServerIdentity?
    let result: Result?
    let error: RemoteError?
  }

  /// A reply that no request is waiting for can only report a failure of the stream itself.
  struct Failure: Decodable {
    struct Body: Decodable { let error: RemoteError? }
    let service: Body
  }

  /// Reads the frame type first and then decodes the matching body from the same parse.
  private enum Tagged: Decodable {
    case service(id: String)
    case snapshot(SnapshotFrame)
    case batch(BatchFrame)
    case metadata(MetadataFrame)
    case ignored

    private enum Key: String, CodingKey { case type, service }
    private struct ServiceID: Decodable { let id: String }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: Key.self)
      switch try container.decode(String.self, forKey: .type) {
      case "service":
        guard let service = try container.decodeIfPresent(ServiceID.self, forKey: .service) else {
          throw ServerServiceError.invalidResponse
        }
        self = .service(id: service.id)
      case "session.snapshot": self = .snapshot(try SnapshotFrame(from: decoder))
      case "session.batch": self = .batch(try BatchFrame(from: decoder))
      case "session.metadata": self = .metadata(try MetadataFrame(from: decoder))
      default: self = .ignored
      }
    }
  }

  /// Unknown frame types are ignored. A known type that does not decode is an invalid response.
  static func decode(_ line: Data, identity: ServerIdentity) throws -> Frame {
    do {
      switch try JSONDecoder().decode(Tagged.self, from: line) {
      case .service(let id):
        return .service(id: id)
      case .snapshot(let frame):
        return .event(
          .snapshot(
            ServerSessionEvent.Snapshot(
              identity: identity, cause: frame.cause, sequence: frame.sequence,
              sessionRevision: frame.sessionRevision, lineage: frame.lineage,
              rows: frame.snapshot.rows, resetTerminals: frame.resetTerminals ?? [],
              terminalMetadata: frame.terminalMetadata ?? [:],
              programStatus: frame.programStatus ?? [:])))
      case .batch(let frame):
        return .event(
          .batch(
            ServerSessionEvent.Batch(
              sequence: frame.sequence, sessionRevision: frame.sessionRevision,
              upserts: frame.upserts.rows, deletes: frame.deletes ?? [], reveal: frame.reveal)))
      case .metadata(let frame):
        return .event(
          .metadata(
            ServerSessionMetadata(
              terminal: frame.terminalMetadata ?? [:], programStatus: frame.programStatus ?? [:])))
      case .ignored:
        return .ignored
      }
    } catch is DecodingError {
      throw ServerServiceError.invalidResponse
    }
  }

  private struct SnapshotFrame: Decodable {
    let cause: String
    let sequence: UInt64
    let sessionRevision: String
    let lineage: ServerSessionService.Lineage
    let snapshot: Rows
    let resetTerminals: [String]?
    let terminalMetadata: [String: ServerSessionService.TerminalMetadata]?
    let programStatus: [String: [ProgramStatusRecord]]?
  }

  private struct BatchFrame: Decodable {
    let sequence: UInt64
    let sessionRevision: String
    let upserts: Rows
    let deletes: [ServerSessionEvent.Delete]?
    let reveal: ServerSessionEvent.Reveal?
  }

  private struct MetadataFrame: Decodable {
    let terminalMetadata: [String: ServerSessionService.TerminalMetadata]?
    let programStatus: [String: [ProgramStatusRecord]]?
  }

  /// A table the server left out of a batch's upserts is empty.
  private struct Rows: Decodable {
    let rows: ServerSessionSnapshot

    private enum Key: String, CodingKey {
      case windows, workspaces, workspaceTabs, paneTabs, layoutSnapshots
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: Key.self)
      rows = ServerSessionSnapshot(
        windows: try container.decodeIfPresent([ServerSessionSnapshot.Window].self, forKey: .windows)
          ?? [],
        workspaces: try container.decodeIfPresent(
          [ServerSessionSnapshot.Workspace].self, forKey: .workspaces) ?? [],
        workspaceTabs: try container.decodeIfPresent(
          [ServerSessionSnapshot.WorkspaceTab].self, forKey: .workspaceTabs) ?? [],
        paneTabs: try container.decodeIfPresent(
          [ServerSessionSnapshot.PaneTab].self, forKey: .paneTabs) ?? [],
        layoutSnapshots: try container.decodeIfPresent(
          [ServerSessionSnapshot.Layout].self, forKey: .layoutSnapshots) ?? [])
    }
  }
}
