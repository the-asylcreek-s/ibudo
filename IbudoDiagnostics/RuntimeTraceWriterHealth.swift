/// Passive writer state. A historical failure does not override a later successful write.
public struct RuntimeTraceWriterHealth: Equatable, Sendable {
  public enum WriteState: String, Sendable { case unknown, available, failed }
  public enum Failure: String, Sendable { case write, prune }
  public let writeState: WriteState
  public let pendingLineCount: Int
  public let flushScheduled: Bool
  public let cumulativeDroppedLineCount: Int
  public let lastFailure: Failure?
}
