import Foundation
import IbudoCore
import IbudoDiagnostics

public struct BrowserRuntimeDiagnosticEvent: Equatable, Sendable {
  public enum Name: String, CaseIterable, Sendable {
    case open = "browser.open"
    case navigate = "browser.navigate"
    case loadStarted = "browser.load_started"
    case loadCommitted = "browser.load_committed"
    case loadFinished = "browser.load_finished"
    case loadFailed = "browser.load_failed"
    case metadataUpdated = "browser.metadata_updated"
    case restoreDeferred = "browser.restore_deferred"
    case restoreLoaded = "browser.restore_loaded"
    case runtimeReleased = "browser.runtime_released"
    case urlDenied = "browser.url_denied"
    case profileUnavailable = "browser.profile_unavailable"

    public static let allPlanNames: [Name] = [
      .open,
      .navigate,
      .loadStarted,
      .loadCommitted,
      .loadFinished,
      .loadFailed,
      .metadataUpdated,
      .restoreDeferred,
      .restoreLoaded,
      .runtimeReleased,
      .urlDenied,
      .profileUnavailable,
    ]
  }

  public var name: Name
  public var paneContentID: PaneContentID
  public var profileID: BrowserProfileID
  public var url: URL?
  public var classification: BrowserURLClassification?
  public var failureCode: String?

  public init(
    name: Name,
    paneContentID: PaneContentID,
    profileID: BrowserProfileID,
    url: URL? = nil,
    classification: BrowserURLClassification? = nil,
    failureCode: String? = nil
  ) {
    self.name = name
    self.paneContentID = paneContentID
    self.profileID = profileID
    self.url = url
    self.classification = classification
    self.failureCode = Self.safeFailureCode(failureCode)
  }

  private static func safeFailureCode(_ value: String?) -> String? {
    guard let value else {
      return nil
    }
    let lowercased = value.lowercased()
    let sensitiveMarkers = ["auth", "token", "cookie", "dom", "screenshot", "password", "secret"]
    guard !sensitiveMarkers.contains(where: lowercased.contains) else {
      return "redacted"
    }
    let allowed = value.lowercased().unicodeScalars.map { scalar in
      CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "_"
    }
    return String(allowed).prefixString(64)
  }
}

public struct BrowserRuntimeTraceEvent: Equatable, Sendable {
  public var name: BrowserRuntimeDiagnosticEvent.Name
  public var paneContentID: PaneContentID
  public var profileID: BrowserProfileID
  public var scheme: String?
  public var host: String?
  public var classification: BrowserURLClassification?
  public var failureCode: String?

  public init(_ event: BrowserRuntimeDiagnosticEvent) {
    name = event.name
    paneContentID = event.paneContentID
    profileID = event.profileID
    scheme = event.url?.scheme?.lowercased()
    host = event.url?.host(percentEncoded: false)?.lowercased()
    classification = event.classification
    failureCode = event.failureCode
  }
}

public typealias BrowserRuntimeTraceRecorder = @MainActor (BrowserRuntimeTraceEvent) -> Void

enum BrowserRuntimeURLClassifier {
  static func classification(for url: URL) -> BrowserURLClassification {
    let result = BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    )

    switch result {
    case .embeddedLoad(_, let classification):
      return classification
    case .emptyNewPane:
      return .emptyNewPane
    case .externalHandoff:
      return .externalHandoff
    case .denied:
      return .denied
    }
  }
}

public struct BrowserRuntimeDiagnostics: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func record(_ event: BrowserRuntimeDiagnosticEvent) {
    let span = traceRecorder.startSpan(
      name: event.name.rawValue,
      category: .paneLifecycle,
      attributes: attributes(for: event)
    )
    span.finish(status: .succeeded)
  }

  public func recordDeniedURL(
    paneContentID: PaneContentID,
    profileID: BrowserProfileID,
    reason: BrowserURLDenialReason,
    rawInput _: String
  ) {
    var event = BrowserRuntimeDiagnosticEvent(
      name: .urlDenied,
      paneContentID: paneContentID,
      profileID: profileID
    )
    event.failureCode = reason.rawValue
    var attributes = attributes(for: event)
    attributes["browser.url.denial_reason"] = .string(reason.rawValue)
    let span = traceRecorder.startSpan(
      name: BrowserRuntimeDiagnosticEvent.Name.urlDenied.rawValue,
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: .succeeded)
  }

  public func recordExternalHandoff(
    _ request: BrowserExternalOpenRequest,
    result: BrowserExternalOpenResult
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "browser.external.source": .string(Self.sourceName(request.source)),
      "browser.external.disposition": .string(Self.dispositionName(request.disposition)),
      "browser.external.result": .string(Self.resultName(result)),
      "browser.url.scheme": .string(request.url.scheme?.lowercased() ?? "none"),
      "browser.url.host": .string(
        request.url.host(percentEncoded: false)?.lowercased() ?? "none"),
    ]
    if case .browserPane(let paneID) = request.source {
      attributes["browser.pane_content_id"] = .string(paneID.rawValue)
    }
    let span = traceRecorder.startSpan(
      name: "browser.external_handoff",
      category: .paneLifecycle,
      attributes: attributes
    )
    span.finish(status: result == .accepted ? .succeeded : .failed)
  }

  private static func sourceName(_ source: BrowserExternalOpenSource) -> String {
    switch source {
    case .browserPane: "browser_pane"
    case .action(let actionID): "action:\(actionID.rawValue)"
    }
  }

  private static func dispositionName(
    _ disposition: BrowserExternalNavigationDisposition
  ) -> String {
    switch disposition {
    case .scriptedPopup: "scripted_popup"
    case .newWindow: "new_window"
    case .externalScheme: "external_scheme"
    case .systemBrowser: "system_browser"
    }
  }

  private static func resultName(_ result: BrowserExternalOpenResult) -> String {
    switch result {
    case .accepted: "accepted"
    case .declined: "declined"
    }
  }

  private func attributes(
    for event: BrowserRuntimeDiagnosticEvent
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "browser.pane_content_id": .string(event.paneContentID.rawValue),
      "browser.profile_id": .string(event.profileID.rawValue),
    ]

    if let url = event.url {
      attributes["browser.url.scheme"] = .string(url.scheme?.lowercased() ?? "none")
      attributes["browser.url.host"] = .string(url.host(percentEncoded: false)?.lowercased() ?? "none")
    }

    if let classification = event.classification {
      attributes["browser.url.classification"] = .string(classification.rawValue)
    }

    if let failureCode = event.failureCode {
      attributes["browser.failure_code"] = .string(failureCode)
    }

    return attributes
  }
}

private extension String.SubSequence {
  func prefixString(_ length: Int) -> String {
    String(prefix(length))
  }
}

private extension String {
  func prefixString(_ length: Int) -> String {
    String(prefix(length))
  }
}
