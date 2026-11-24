import Foundation
import IbudoCore

public struct LocalControlConfirmationBinding: Equatable, Sendable {
  public enum Owner: Equatable, Sendable {
    case local
    case forwarded(serverID: String, graphID: UUID)
  }

  let owner: Owner
  let request: ActionRequest
  let target: [String: String]
  let appBootID: String
  let generation: Int

  public init(
    request: ActionRequest, target: [String: String], appBootID: String, generation: Int,
    owner: Owner = .local
  ) {
    self.owner = owner
    self.request = request
    self.target = target
    self.appBootID = appBootID
    self.generation = generation
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.owner == rhs.owner && lhs.request.id == rhs.request.id && lhs.target == rhs.target
      && lhs.appBootID == rhs.appBootID && lhs.generation == rhs.generation
      && exactPayload(lhs.request.payload) == exactPayload(rhs.request.payload)
  }

  // Swift String equality folds canonical Unicode equivalents. Bind the decoded payload verbatim.
  private static func exactPayload(_ payload: [String: ActionPayload]) -> [Data: ExactValue] {
    Dictionary(
      uniqueKeysWithValues: payload.map { key, value in
        let exactValue: ExactValue
        switch value {
        case .string(let string): exactValue = .string(Data(string.utf8))
        case .number(let number): exactValue = .number(number.bitPattern)
        case .bool(let bool): exactValue = .bool(bool)
        case .null: exactValue = .null
        }
        return (Data(key.utf8), exactValue)
      })
  }

  private enum ExactValue: Equatable {
    case string(Data)
    case number(UInt64)
    case bool(Bool)
    case null
  }
}

public struct LocalControlConfirmations: Sendable {
  public static let ttlSeconds = 30
  private static let capacity = 64

  public struct Challenge: Sendable {
    let binding: LocalControlConfirmationBinding
    public let confirmation: ActionDispatchConfirmation
    let expires: ContinuousClock.Instant

    public func matches(_ binding: LocalControlConfirmationBinding) -> Bool {
      self.binding == binding
    }
  }

  private var challenges: [UUID: Challenge] = [:]

  public init() {}

  public mutating func issue(
    binding: LocalControlConfirmationBinding,
    confirmation: ActionDispatchConfirmation,
    now: ContinuousClock.Instant = ContinuousClock.now
  ) -> UUID {
    challenges = challenges.filter { _, challenge in
      challenge.binding.owner != binding.owner || challenge.binding.request.id != binding.request.id
        || challenge.binding.target != binding.target
    }
    if challenges.count >= Self.capacity,
      let oldest = challenges.min(by: { $0.value.expires < $1.value.expires })?.key
    {
      challenges.removeValue(forKey: oldest)
    }
    let token = UUID()
    challenges[token] = Challenge(
      binding: binding, confirmation: confirmation,
      expires: now.advanced(by: .seconds(Self.ttlSeconds)))
    return token
  }

  public mutating func take(
    _ token: UUID, now: ContinuousClock.Instant = ContinuousClock.now
  ) -> Result<Challenge, LocalControlRequestError> {
    guard let challenge = challenges.removeValue(forKey: token) else {
      return .failure(
        LocalControlRequestError(
          code: .invalidConfirmation, diagnosticCode: "confirmation_token_unknown_or_used"))
    }
    guard challenge.expires > now else {
      return .failure(
        LocalControlRequestError(
          code: .invalidConfirmation, diagnosticCode: "confirmation_token_expired"))
    }
    return .success(challenge)
  }
}

public struct LocalControlOperations: Sendable {
  public enum Status: Equatable, Sendable {
    case pending
    case succeeded([String: LocalControlJSONValue])
    case failed(LocalControlErrorDetail, continuation: [String: LocalControlJSONValue] = [:])
  }

  private var statuses: [UUID: Status] = [:]
  private var completed: [UUID] = []
  private let capacity: Int

  public init(capacity: Int = 64) {
    precondition(capacity > 0)
    self.capacity = capacity
  }

  public mutating func start() -> UUID? {
    if statuses.count >= capacity {
      guard !completed.isEmpty else { return nil }
      statuses.removeValue(forKey: completed.removeFirst())
    }
    let id = UUID()
    statuses[id] = .pending
    return id
  }

  public mutating func finish(_ id: UUID, status: Status) {
    guard statuses[id] == .pending, status != .pending else { return }
    statuses[id] = status
    completed.append(id)
  }

  public func status(_ id: UUID) -> Status? {
    statuses[id]
  }
}
