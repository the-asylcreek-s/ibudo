import Foundation
import Observation

public struct ImagePasteActivityRequest: Equatable {
  public let id = UUID()
  public let eventID: String
  public init(eventID: String) { self.eventID = eventID }
}

@MainActor
@Observable
public final class ImagePastePresentation {
  public var activityEvent: [String: ImagePasteActivityRequest] = [:]
  public init() {}
  public func consumeActivityRequest(_ request: ImagePasteActivityRequest, windowID: String) {
    if activityEvent[windowID]?.id == request.id { activityEvent[windowID] = nil }
  }
}
