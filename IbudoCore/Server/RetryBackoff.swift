/// Delay between retries against an unreachable server: doubles from `initial` up to `maximum`.
public struct RetryBackoff: Sendable {
  public let initial: Duration
  public let maximum: Duration
  private var upcoming: Duration

  public init(initial: Duration = .seconds(1), maximum: Duration = .seconds(10)) {
    self.initial = initial
    self.maximum = maximum
    upcoming = initial
  }

  public mutating func nextDelay() -> Duration {
    let delay = upcoming
    upcoming = min(upcoming * 2, maximum)
    return delay
  }

  public mutating func reset() { upcoming = initial }
}
