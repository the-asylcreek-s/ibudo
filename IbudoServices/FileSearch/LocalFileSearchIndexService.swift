import Foundation
import IbudoCore

public struct LocalFileSearchIndexRequest: Sendable, Equatable {
  private let payload: Payload
  /// The exact names the scan leaves out.
  public var noise: [String]
  public var budget: FileSearchScannerBudget

  public init(
    rootIdentity: FileSearchRootIdentity,
    noise: [String],
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) {
    self.payload = .validated(rootIdentity)
    self.noise = noise
    self.budget = budget
  }

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    rootPath: String,
    sourcePaneContentID: PaneContentID,
    rootGeneration: FileTreeContextGeneration = .initial,
    indexGeneration: FileSearchIndexGeneration = .initial,
    contentRevision: FileSearchContentRevision = .initial,
    noise: [String],
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) {
    self.payload = .raw(
      RawPayload(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: sourcePaneContentID,
        rootGeneration: rootGeneration,
        indexGeneration: indexGeneration,
        contentRevision: contentRevision
      )
    )
    self.noise = noise
    self.budget = budget
  }

  public var rootIdentity: FileSearchRootIdentity? {
    guard case .validated(let identity) = payload else {
      return nil
    }
    return identity
  }

  public var workspaceID: WorkspaceID { rawPayload.workspaceID }
  public var workspaceTabID: WorkspaceTabID { rawPayload.workspaceTabID }
  public var rootPath: String { rawPayload.rootPath }
  public var sourcePaneContentID: PaneContentID { rawPayload.sourcePaneContentID }
  public var rootGeneration: FileTreeContextGeneration { rawPayload.rootGeneration }
  public var indexGeneration: FileSearchIndexGeneration { rawPayload.indexGeneration }
  public var contentRevision: FileSearchContentRevision { rawPayload.contentRevision }

  private var rawPayload: RawPayload {
    switch payload {
    case .validated(let identity):
      RawPayload(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration,
        indexGeneration: identity.indexGeneration,
        contentRevision: identity.contentRevision
      )
    case .raw(let rawPayload):
      rawPayload
    }
  }

  private enum Payload: Sendable, Equatable {
    case validated(FileSearchRootIdentity)
    case raw(RawPayload)
  }

  private struct RawPayload: Sendable, Equatable {
    var workspaceID: WorkspaceID
    var workspaceTabID: WorkspaceTabID
    var rootPath: String
    var sourcePaneContentID: PaneContentID
    var rootGeneration: FileTreeContextGeneration
    var indexGeneration: FileSearchIndexGeneration
    var contentRevision: FileSearchContentRevision
  }
}

public struct LocalFileSearchIndexResult: Sendable, Equatable {
  public var rootIdentity: FileSearchRootIdentity?
  public var records: [FileSearchRecord]
  public var status: FileSearchIndexStatus
  public var summary: FileSearchIndexSummary
  public var diagnostics: FileSearchDiagnostics
  /// Where the server's change reports for this snapshot continue; nil when nothing reports them.
  public var feed: FileSearchIndexFeedToken?

  public init(
    rootIdentity: FileSearchRootIdentity?,
    records: [FileSearchRecord],
    status: FileSearchIndexStatus,
    summary: FileSearchIndexSummary,
    diagnostics: FileSearchDiagnostics,
    feed: FileSearchIndexFeedToken? = nil
  ) {
    self.rootIdentity = rootIdentity
    self.records = records
    self.status = status
    self.summary = summary
    self.diagnostics = diagnostics
    self.feed = feed
  }
}
