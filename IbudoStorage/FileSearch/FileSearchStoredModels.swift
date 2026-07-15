import Foundation
import IbudoCore

public struct FileSearchStoredSnapshot: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let status: FileSearchIndexStatus
  public let records: [FileSearchRecord]

  public init(
    root: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    records: [FileSearchRecord]
  ) {
    self.root = root
    self.status = status
    self.records = records
  }
}

public struct FileSearchStoredResult: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let status: FileSearchIndexStatus
  public let query: FileSearchQuery
  public let results: [FileSearchResult]

  public init(
    root: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    query: FileSearchQuery,
    results: [FileSearchResult]
  ) {
    self.root = root
    self.status = status
    self.query = query
    self.results = results
  }
}

public struct FileSearchStoredRecordReadMeasurement: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let rowCount: Int
  public let queryDurationMilliseconds: Double
  public let materializationDurationMilliseconds: Double

  public init(
    root: FileSearchRootIdentity,
    rowCount: Int,
    queryDurationMilliseconds: Double,
    materializationDurationMilliseconds: Double
  ) {
    self.root = root
    self.rowCount = rowCount
    self.queryDurationMilliseconds = queryDurationMilliseconds
    self.materializationDurationMilliseconds = materializationDurationMilliseconds
  }
}
