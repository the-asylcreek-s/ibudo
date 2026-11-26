import Foundation

public enum CopyPickerOwner: Hashable, Sendable {
  case local
  case server(String)

  public var serverID: String? {
    if case .server(let id) = self { return id }
    return nil
  }

  public func endpoint(sshPane: PaneContentID?) -> CopyPickerEndpoint {
    sshPane.map { .ssh(self, $0) } ?? filesystem
  }

  public var filesystem: CopyPickerEndpoint {
    switch self {
    case .local: .local
    case .server(let id): .server(id)
    }
  }
}

public enum CopyPickerEndpoint: Hashable, Sendable {
  case local
  case server(String)
  case ssh(CopyPickerOwner, PaneContentID)

  public static func remote(_ pane: PaneContentID) -> Self { .ssh(.local, pane) }

  public enum Kind: String, Sendable { case local, managedSSH, forwarded }

  public var kind: Kind {
    switch self {
    case .local: .local
    case .server: .forwarded
    case .ssh: .managedSSH
    }
  }

  public var owner: CopyPickerOwner {
    switch self {
    case .local: .local
    case .server(let id): .server(id)
    case .ssh(let owner, _): owner
    }
  }

  public var paneID: PaneContentID? {
    if case .ssh(_, let pane) = self { return pane }
    return nil
  }
}

public struct CopyPickerEndpointOption: Identifiable, Sendable {
  public let id: CopyPickerEndpoint
  public let label: String
  public let profileID: UUID?
  public let disabledReason: String?
  public let sourceDisabledReason: String?
  public let destinationDisabledReason: String?

  public init(
    id: CopyPickerEndpoint, label: String, profileID: UUID? = nil, disabledReason: String? = nil,
    sourceDisabledReason: String? = nil, destinationDisabledReason: String? = nil
  ) {
    self.id = id
    self.label = label
    self.profileID = profileID
    self.disabledReason = disabledReason
    self.sourceDisabledReason = sourceDisabledReason
    self.destinationDisabledReason = destinationDisabledReason
  }
}

public struct CopyPickerEndpoints: Sendable {
  public struct Group: Identifiable, Sendable {
    public let id: CopyPickerOwner
    public let label: String
    public let options: [CopyPickerEndpointOption]
  }

  public struct Selection: Sendable {
    public let source: CopyPickerEndpoint
    public let destination: CopyPickerEndpoint
    public let folder: String?
  }

  public let groups: [Group]
  private let options: [CopyPickerEndpoint: CopyPickerEndpointOption]

  public init(_ options: [CopyPickerEndpointOption]) {
    self.options = Dictionary(options.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let byOwner = Dictionary(grouping: self.options.values, by: { $0.id.owner })
    groups = byOwner.map { owner, options in
      let filesystem = options.first { $0.id == owner.filesystem }
      let sessions = options.filter { $0.id.paneID != nil }
        .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
      return Group(
        id: owner, label: filesystem?.label ?? owner.serverID ?? "This Mac",
        options: (filesystem.map { [$0] } ?? []) + sessions)
    }.sorted {
      if $0.id == .local { return true }
      if $1.id == .local { return false }
      let order = $0.label.localizedStandardCompare($1.label)
      return order == .orderedSame
        ? ($0.id.serverID ?? "") < ($1.id.serverID ?? "") : order == .orderedAscending
    }
  }

  public subscript(_ id: CopyPickerEndpoint) -> CopyPickerEndpointOption? { options[id] }

  public func defaults(
    owner: CopyPickerOwner, sshPane: PaneContentID?, folder: String?
  ) -> Selection? {
    let destination = owner.endpoint(sshPane: sshPane)
    guard options[destination] != nil else { return nil }
    return Selection(source: .local, destination: destination, folder: folder)
  }

  public func disabledReason(source: CopyPickerEndpoint, destination: CopyPickerEndpoint) -> String? {
    if source == .local && destination == .local {
      return "Choose a source or destination outside This Mac."
    }
    if let reason = disabledReason(for: source, asSource: true)
      ?? disabledReason(for: destination, asSource: false)
    { return reason }
    switch (source, destination) {
    case (.ssh(.local, _), .server), (.server, .ssh(.local, _)):
      return "Copying between a managed SSH session and a server filesystem is unavailable."
    default:
      return nil
    }
  }

  public func disabledReason(for endpoint: CopyPickerEndpoint, asSource: Bool) -> String? {
    guard let option = options[endpoint] else { return "This endpoint is unavailable." }
    if case .ssh(.server, _) = endpoint {
      return "Copying through a server-owned SSH session is unavailable."
    }
    return option.disabledReason
      ?? (asSource ? option.sourceDisabledReason : option.destinationDisabledReason)
  }
}
