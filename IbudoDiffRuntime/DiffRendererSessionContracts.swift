import IbudoCore

public enum DiffRendererBridgeError: Error, Equatable, Sendable {
  case unavailableDocument
  case superseded
}

public protocol DiffRendererIntentConsuming: Sendable {
  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async
}

public struct DisabledDiffRendererIntentConsumer: DiffRendererIntentConsuming {
  public init() {}
  public func consume(_: DiffRendererIntent, identity _: DiffRendererIdentity) async {}
}
