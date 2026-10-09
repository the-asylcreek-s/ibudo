import Foundation
import Observation

public struct ImagePasteProgress: Equatable, Sendable {
  public var running: Int
  public var queued: Int
  public init(running: Int = 0, queued: Int = 0) {
    self.running = running
    self.queued = queued
  }
  public var isActive: Bool { running + queued > 0 }
}

public struct ImagePasteActivityRequest: Equatable {
  public let id = UUID()
  public let eventID: String
  public init(eventID: String) { self.eventID = eventID }
}

@MainActor
@Observable
public final class ImagePastePresentation {
  public var progress: [String: ImagePasteProgress] = [:]
  public var activityEvent: [String: ImagePasteActivityRequest] = [:]
  public init() {}
  public func consumeActivityRequest(_ request: ImagePasteActivityRequest, windowID: String) {
    if activityEvent[windowID]?.id == request.id { activityEvent[windowID] = nil }
  }
}
