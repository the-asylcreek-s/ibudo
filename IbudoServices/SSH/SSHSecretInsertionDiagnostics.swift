import Foundation

public enum SSHSecretInsertionDurationBucket: String, Sendable, Equatable, CaseIterable {
  case underOneHundredMilliseconds = "under_100_milliseconds"
  case underOneSecond = "under_one_second"
  case oneSecondOrMore = "one_second_or_more"

  init(duration: TimeInterval) {
    switch max(0, duration) {
    case ..<0.1:
      self = .underOneHundredMilliseconds
    case ..<1:
      self = .underOneSecond
    default:
      self = .oneSecondOrMore
    }
  }
}

public struct SSHSecretInsertionDiagnostics: Sendable {
  public typealias Sink = @Sendable ([String: String]) throws -> Void

  private let sink: Sink

  public init(sink: @escaping Sink = { _ in }) {
    self.sink = sink
  }

  public func recordTargetChanged(at timestamp: Date = Date()) {
    record(
      outcome: .targetChanged,
      startedAt: timestamp,
      finishedAt: timestamp,
      deliveryMayBePartial: false)
  }

  func record(
    outcome: SSHSecretInsertionOutcome,
    startedAt: Date,
    finishedAt: Date,
    deliveryMayBePartial: Bool
  ) {
    var fields = [
      "operation_family": "ssh_secret_insertion",
      "outcome": outcome.rawValue,
      "duration_bucket": SSHSecretInsertionDurationBucket(
        duration: finishedAt.timeIntervalSince(startedAt)
      ).rawValue,
    ]
    if outcome == .deliveryFailed {
      fields["delivery_may_be_partial"] = String(deliveryMayBePartial)
    }
    try? sink(fields)
  }
}
