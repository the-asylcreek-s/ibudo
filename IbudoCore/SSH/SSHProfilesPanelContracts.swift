import Foundation

public struct SSHProfilesInvalidRowInput: Sendable, Equatable {
  public let profileID: UUID?
  public let reasonCodes: [SSHProfileFieldReasonCode]

  public init(profileID: UUID?, reasonCodes: [SSHProfileFieldReasonCode]) throws {
    guard reasonCodes.count <= SSHProfileLimits.maxFieldReasonCodes else {
      throw SSHProfileValidationError.tooManyFieldReasonCodes
    }
    guard !reasonCodes.isEmpty, Set(reasonCodes).count == reasonCodes.count else {
      throw SSHProfileValidationError.invalidReasonCodes
    }
    self.profileID = profileID
    self.reasonCodes = reasonCodes
  }
}

public struct SSHProfilesLoadedSnapshot: Sendable, Equatable {
  public let validProfiles: [SSHProfile]
  public let invalidProfiles: [SSHProfilesInvalidRowInput]

  public init(
    validProfiles: [SSHProfile],
    invalidProfiles: [SSHProfilesInvalidRowInput]
  ) {
    self.validProfiles = validProfiles
    self.invalidProfiles = invalidProfiles
  }
}

public enum SSHProfilesRefreshFailure: String, Sendable, Codable, Equatable {
  case loadFailed = "load_failed"
}

public enum SSHProfilesRuntimeSnapshot: Sendable, Equatable {
  case initialLoading
  case loaded(SSHProfilesLoadedSnapshot)
  case refreshFailed(
    failure: SSHProfilesRefreshFailure,
    lastSafeSnapshot: SSHProfilesLoadedSnapshot?
  )
}

public struct SSHProfileSearchProjection: Sendable, Equatable {
  public let displayName: String
  public let address: String
  public let username: String?
  public let literalImportedAlias: String?
  public let tags: [String]

  public init(
    displayName: String,
    address: String,
    username: String?,
    literalImportedAlias: String?,
    tags: [String]
  ) {
    self.displayName = displayName
    self.address = address
    self.username = username
    self.literalImportedAlias = Self.literalAlias(literalImportedAlias)
    self.tags = tags
  }

  public init(profile: SSHProfile) {
    self.init(
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      literalImportedAlias: profile.sourceProvenance?.hostSelector,
      tags: profile.tags
    )
  }

  private static func literalAlias(_ value: String?) -> String? {
    guard let value,
      !value.contains(where: { "*?!".contains($0) }),
      !value.contains(where: \Character.isWhitespace)
    else { return nil }
    return value
  }
}

public enum SSHProfileMatching {
  public static func matches(
    _ profile: SSHProfile,
    query: String,
    locale: Locale = .current
  ) -> Bool {
    matches(SSHProfileSearchProjection(profile: profile), query: query, locale: locale)
  }

  public static func matches(
    _ projection: SSHProfileSearchProjection,
    query: String,
    locale: Locale = .current
  ) -> Bool {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return true }

    return searchableValues(for: projection).contains {
      $0.range(of: query, options: .caseInsensitive, locale: locale) != nil
    }
  }

  private static func searchableValues(for projection: SSHProfileSearchProjection) -> [String] {
    var values = [projection.displayName, projection.address]
    if let username = projection.username {
      values.append(username)
    }
    if let hostAlias = projection.literalImportedAlias {
      values.append(hostAlias)
    }
    values.append(contentsOf: projection.tags)
    return values
  }
}

public struct SSHProfilePanelFilter: Sendable, Equatable {
  public let favoritesOnly: Bool
  public let selectedTags: Set<String>

  public init(favoritesOnly: Bool = false, selectedTags: Set<String> = []) {
    self.favoritesOnly = favoritesOnly
    self.selectedTags = selectedTags
  }

  fileprivate func matches(_ profile: SSHProfile, locale: Locale) -> Bool {
    guard !favoritesOnly || profile.isFavorite else { return false }
    guard !selectedTags.isEmpty else { return true }
    return profile.tags.contains { tag in
      selectedTags.contains { selectedTag in
        tag.compare(selectedTag, options: .caseInsensitive, locale: locale) == .orderedSame
      }
    }
  }
}

public enum SSHProfilePaneProjectionInput: Sendable, Equatable {
  case manual(processState: SSHProcessState)
  case profile(profileID: UUID, processState: SSHProcessState)
}

public struct SSHProfileProcessCounts: Sendable, Equatable {
  public static let zero = SSHProfileProcessCounts()

  public let notStarted: UInt
  public let launching: UInt
  public let running: UInt
  public let exited: UInt
  public let cancelled: UInt
  public let launchFailed: UInt

  public init(
    notStarted: UInt = 0,
    launching: UInt = 0,
    running: UInt = 0,
    exited: UInt = 0,
    cancelled: UInt = 0,
    launchFailed: UInt = 0
  ) {
    self.notStarted = notStarted
    self.launching = launching
    self.running = running
    self.exited = exited
    self.cancelled = cancelled
    self.launchFailed = launchFailed
  }

  public var totalCount: UInt {
    notStarted + launching + running + exited + cancelled + launchFailed
  }

  public func count(for state: SSHProcessState) -> UInt {
    switch state {
    case .notStarted: notStarted
    case .launching: launching
    case .running: running
    case .exited: exited
    case .cancelled: cancelled
    case .launchFailed: launchFailed
    }
  }

  public var nonzeroCounts: [SSHProcessStateCount] {
    SSHProcessState.allCases.compactMap { state in
      let count = count(for: state)
      return count == 0 ? nil : SSHProcessStateCount(state: state, count: count)
    }
  }

  public var presentationFacts: [SSHProcessPresentationFact] {
    guard totalCount > 0 else {
      return [SSHProcessPresentationFact(state: nil, count: 0)]
    }
    return nonzeroCounts.map {
      SSHProcessPresentationFact(state: $0.state, count: $0.count)
    }
  }

  fileprivate func adding(_ state: SSHProcessState) -> Self {
    Self(
      notStarted: notStarted + (state == .notStarted ? 1 : 0),
      launching: launching + (state == .launching ? 1 : 0),
      running: running + (state == .running ? 1 : 0),
      exited: exited + (state == .exited ? 1 : 0),
      cancelled: cancelled + (state == .cancelled ? 1 : 0),
      launchFailed: launchFailed + (state == .launchFailed ? 1 : 0)
    )
  }
}

public struct SSHProcessStateCount: Sendable, Equatable {
  public let state: SSHProcessState
  public let count: UInt

  public init(state: SSHProcessState, count: UInt) {
    self.state = state
    self.count = count
  }
}

public struct SSHProcessPresentationFact: Sendable, Equatable {
  public let state: SSHProcessState?
  public let count: UInt

  public init(state: SSHProcessState?, count: UInt) {
    self.state = state
    self.count = count
  }

  public var label: String {
    switch state {
    case .notStarted: "Not started"
    case .launching: "Launching"
    case .running: "Process running"
    case .exited: "Exited"
    case .cancelled: "Cancelled"
    case .launchFailed: "Launch failed"
    case nil: "No open panes"
    }
  }
}

public enum SSHProfilePaneAggregation {
  public static func countsByProfile(
    _ panes: some Sequence<SSHProfilePaneProjectionInput>
  ) -> [UUID: SSHProfileProcessCounts] {
    panes.reduce(into: [:]) { result, pane in
      guard case .profile(let profileID, let processState) = pane else { return }
      result[profileID] = result[profileID, default: .zero].adding(processState)
    }
  }
}

public struct SSHProfilesPanelValidRow: Sendable, Equatable {
  public let profile: SSHProfile
  public let processCounts: SSHProfileProcessCounts

  public init(profile: SSHProfile, processCounts: SSHProfileProcessCounts) {
    self.profile = profile
    self.processCounts = processCounts
  }
}

public struct SSHProfilesPanelInvalidRow: Sendable, Equatable {
  public let input: SSHProfilesInvalidRowInput
  public let processCounts: SSHProfileProcessCounts

  public init(input: SSHProfilesInvalidRowInput, processCounts: SSHProfileProcessCounts) {
    self.input = input
    self.processCounts = processCounts
  }
}

public struct SSHProfilesPanelProjection: Sendable, Equatable {
  public let validRows: [SSHProfilesPanelValidRow]
  public let invalidRows: [SSHProfilesPanelInvalidRow]

  public init(
    validRows: [SSHProfilesPanelValidRow],
    invalidRows: [SSHProfilesPanelInvalidRow]
  ) {
    self.validRows = validRows
    self.invalidRows = invalidRows
  }

  public static func make(
    loadedSnapshot: SSHProfilesLoadedSnapshot,
    query: String = "",
    filter: SSHProfilePanelFilter = SSHProfilePanelFilter(),
    locale: Locale = .current,
    panes: [SSHProfilePaneProjectionInput] = []
  ) -> Self {
    let counts = SSHProfilePaneAggregation.countsByProfile(panes)
    return Self(
      validRows: filteredAndOrderedProfiles(
        loadedSnapshot.validProfiles,
        query: query,
        filter: filter,
        locale: locale
      ).map {
        SSHProfilesPanelValidRow(
          profile: $0,
          processCounts: counts[$0.id, default: .zero]
        )
      },
      invalidRows: loadedSnapshot.invalidProfiles.map {
        SSHProfilesPanelInvalidRow(
          input: $0,
          processCounts: $0.profileID.flatMap { counts[$0] } ?? .zero
        )
      }
    )
  }

  public static func filteredAndOrderedProfiles(
    _ profiles: [SSHProfile],
    query: String = "",
    filter: SSHProfilePanelFilter = SSHProfilePanelFilter(),
    locale: Locale = .current
  ) -> [SSHProfile] {
    profiles
      .filter {
        SSHProfileMatching.matches($0, query: query, locale: locale)
          && filter.matches($0, locale: locale)
      }
      .sorted { orderedBefore($0, $1, locale: locale) }
  }

  private static func orderedBefore(
    _ lhs: SSHProfile,
    _ rhs: SSHProfile,
    locale: Locale
  ) -> Bool {
    if lhs.isFavorite != rhs.isFavorite {
      return lhs.isFavorite
    }
    switch (lhs.lastLaunchAttemptAt, rhs.lastLaunchAttemptAt) {
    case (let lhs?, let rhs?) where lhs != rhs:
      return lhs > rhs
    case (_?, nil):
      return true
    case (nil, _?):
      return false
    default:
      break
    }
    let nameOrder = lhs.displayName.compare(
      rhs.displayName,
      options: .caseInsensitive,
      locale: locale
    )
    if nameOrder != .orderedSame {
      return nameOrder == .orderedAscending
    }
    return lhs.id.uuidString < rhs.id.uuidString
  }
}
