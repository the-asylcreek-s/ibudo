import Foundation

public enum DiffFileRailContractError: Error, Sendable, Equatable {
  case invalidPath
  case invalidIdentifier
  case invalidCount
  case duplicateRowID
  case duplicateActionID
}

public struct RepositoryRelativePath: RawRepresentable, Sendable, Codable, Equatable, Hashable {
  public let rawValue: String
  public var value: String { rawValue }

  public init(_ value: String) throws {
    guard Self.isValid(value) else { throw DiffFileRailContractError.invalidPath }
    rawValue = value
  }

  public init?(rawValue: String) {
    guard Self.isValid(rawValue) else { return nil }
    self.rawValue = rawValue
  }

  public init(from decoder: Decoder) throws {
    try self.init(String(from: decoder))
  }

  public func encode(to encoder: Encoder) throws {
    try rawValue.encode(to: encoder)
  }

  private static func isValid(_ value: String) -> Bool {
    guard !value.isEmpty, !value.hasPrefix("/"), !value.contains("\\"),
      value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      return false
    }
    return value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.isEmpty && $0 != "." && $0 != ".."
    }
  }
}

public struct DiffOpaqueActionID: RawRepresentable, Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) throws {
    guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      rawValue.count <= 256,
      rawValue.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      throw DiffFileRailContractError.invalidIdentifier
    }
    self.rawValue = rawValue
  }

  public init?(rawValue: String) {
    try? self.init(rawValue)
  }

  public init(from decoder: Decoder) throws {
    try self.init(String(from: decoder))
  }

  public func encode(to encoder: Encoder) throws {
    try rawValue.encode(to: encoder)
  }
}

public enum DiffFileRailStagedState: String, Sendable, Codable, Equatable, CaseIterable {
  case unstaged
  case staged
  case partial
}

public enum DiffFileRailContentState: String, Sendable, Codable, Equatable, CaseIterable {
  case current
  case stale
  case fallback
}

public enum DiffFileRailSelectionOrigin: String, Sendable, Codable, Equatable, CaseIterable {
  case native
  case tree
}

public enum DiffLaneIdentity: String, Sendable, Codable, Equatable, CaseIterable {
  case unstaged
  case staged
}

public struct DiffFileRailFilterState: Sendable, Codable, Equatable {
  public static let maximumLength = 256
  public let filterText: String
  public let origin: DiffFileRailSelectionOrigin
  public let revision: Int

  public init(
    filterText: String,
    origin: DiffFileRailSelectionOrigin,
    revision: Int = 0
  ) throws {
    let filterText = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard filterText.count <= Self.maximumLength,
      filterText.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      throw DiffFileRailContractError.invalidIdentifier
    }
    self.filterText = filterText
    self.origin = origin
    self.revision = revision
  }

  private enum CodingKeys: String, CodingKey {
    case filterText
    case origin
    case revision
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      filterText: container.decode(String.self, forKey: .filterText),
      origin: container.decode(DiffFileRailSelectionOrigin.self, forKey: .origin),
      revision: container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
    )
  }
}

public struct DiffFileRailRow: Sendable, Codable, Equatable {
  public let rowID: String
  public let path: RepositoryRelativePath
  public let status: DiffFileStatus
  public let stagedState: DiffFileRailStagedState
  public let additions: Int
  public let deletions: Int
  public let isConflicted: Bool
  public let isPending: Bool
  public let contentState: DiffFileRailContentState
  public let stageActionID: DiffOpaqueActionID?
  public let unstageActionID: DiffOpaqueActionID?

  public init(
    rowID: String,
    path: RepositoryRelativePath,
    status: DiffFileStatus,
    stagedState: DiffFileRailStagedState,
    additions: Int,
    deletions: Int,
    isConflicted: Bool,
    isPending: Bool,
    contentState: DiffFileRailContentState,
    stageActionID: DiffOpaqueActionID?,
    unstageActionID: DiffOpaqueActionID?
  ) throws {
    guard !rowID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw DiffFileRailContractError.invalidIdentifier
    }
    guard additions >= 0, deletions >= 0 else { throw DiffFileRailContractError.invalidCount }
    self.rowID = rowID
    self.path = path
    self.status = status
    self.stagedState = stagedState
    self.additions = additions
    self.deletions = deletions
    self.isConflicted = isConflicted
    self.isPending = isPending
    self.contentState = contentState
    self.stageActionID = stageActionID
    self.unstageActionID = unstageActionID
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case rowID
    case path
    case status
    case stagedState
    case additions
    case deletions
    case isConflicted
    case isPending
    case contentState
    case stageActionID
    case unstageActionID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      rowID: container.decode(String.self, forKey: .rowID),
      path: container.decode(RepositoryRelativePath.self, forKey: .path),
      status: container.decode(DiffFileStatus.self, forKey: .status),
      stagedState: container.decode(DiffFileRailStagedState.self, forKey: .stagedState),
      additions: container.decode(Int.self, forKey: .additions),
      deletions: container.decode(Int.self, forKey: .deletions),
      isConflicted: container.decode(Bool.self, forKey: .isConflicted),
      isPending: container.decode(Bool.self, forKey: .isPending),
      contentState: container.decode(DiffFileRailContentState.self, forKey: .contentState),
      stageActionID: container.decodeIfPresent(DiffOpaqueActionID.self, forKey: .stageActionID),
      unstageActionID: container.decodeIfPresent(
        DiffOpaqueActionID.self, forKey: .unstageActionID)
    )
  }
}

public struct DiffFileRailSnapshot: Sendable, Codable, Equatable {
  public let rows: [DiffFileRailRow]
  public let isVisible: Bool
  public let filterText: String
  public let selectedPath: RepositoryRelativePath?

  public init(
    rows: [DiffFileRailRow],
    isVisible: Bool = true,
    filterText: String = "",
    selectedPath: RepositoryRelativePath? = nil
  ) throws {
    guard Set(rows.map(\.rowID)).count == rows.count else {
      throw DiffFileRailContractError.duplicateRowID
    }
    let actionIDs = rows.flatMap { [$0.stageActionID, $0.unstageActionID].compactMap { $0 } }
    guard Set(actionIDs).count == actionIDs.count else {
      throw DiffFileRailContractError.duplicateActionID
    }
    let filterText = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard filterText.count <= DiffFileRailFilterState.maximumLength,
      filterText.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else { throw DiffFileRailContractError.invalidIdentifier }
    guard selectedPath == nil || rows.contains(where: { $0.path == selectedPath }) else {
      throw DiffFileRailContractError.invalidIdentifier
    }
    self.rows = rows
    self.isVisible = isVisible
    self.filterText = filterText
    self.selectedPath = selectedPath
  }

  private enum CodingKeys: String, CodingKey {
    case rows
    case isVisible
    case filterText
    case selectedPath
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      rows: container.decode([DiffFileRailRow].self, forKey: .rows),
      isVisible: container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true,
      filterText: container.decodeIfPresent(String.self, forKey: .filterText) ?? "",
      selectedPath: container.decodeIfPresent(RepositoryRelativePath.self, forKey: .selectedPath))
  }
}
