import Foundation
import Security
import ServiceManagement

enum ServerLoginStatus {
  case enabled
  case requiresApproval
  case notRegistered
  case unavailable(String)
}

@MainActor
protocol ServerLoginService {
  var status: ServerLoginStatus { get }
  func register() throws
  func unregister() throws
  func openLoginItems()
}

@MainActor
struct ServerLoginStartup {
  let service: any ServerLoginService
  private(set) var status: ServerLoginStatus
  private(set) var errorMessage: String?
  private var failedRequest: Bool?

  init(service: any ServerLoginService) {
    self.service = service
    status = service.status
  }

  static func forCurrentApp() -> Self {
    if LocalTerminalServer.isRunningUnderXCTest {
      return Self(service: TestServerLoginService())
    }
    return Self(service: SystemServerLoginService(bundle: .main))
  }

  mutating func refresh() {
    status = service.status
    // macOS can report the request as pending approval while also throwing, or settle it after the
    // user changes System Settings; the status row then explains what is left to do.
    if let failedRequest, Self.status(status, matches: failedRequest) {
      self.failedRequest = nil
      errorMessage = nil
    }
  }

  mutating func setEnabled(_ enabled: Bool) {
    errorMessage = nil
    failedRequest = nil
    do {
      if enabled {
        try service.register()
      } else {
        try service.unregister()
      }
    } catch {
      let action = enabled ? "turn on" : "turn off"
      failedRequest = enabled
      errorMessage = "Could not \(action) start at login. \(error.localizedDescription)"
    }
    refresh()
  }

  private static func status(_ status: ServerLoginStatus, matches enabled: Bool) -> Bool {
    switch status {
    case .enabled, .requiresApproval: enabled
    case .notRegistered: !enabled
    case .unavailable: false
    }
  }
}

private struct TestServerLoginService: ServerLoginService {
  var status: ServerLoginStatus { .unavailable("Unavailable in tests.") }
  func register() throws {}
  func unregister() throws {}
  func openLoginItems() {}
}

private struct SystemServerLoginService: ServerLoginService {
  private let service: SMAppService?
  private let unavailableReason: String

  init(bundle: Bundle) {
    guard let identifier = bundle.bundleIdentifier else {
      service = nil
      unavailableReason = "This build has no app identifier."
      return
    }
    let plistName = "\(identifier).server-at-login.plist"
    let plist = bundle.bundleURL
      .appendingPathComponent("Contents/Library/LaunchAgents")
      .appendingPathComponent(plistName)
    guard FileManager.default.fileExists(atPath: plist.path) else {
      service = nil
      unavailableReason = "This build is missing its login agent."
      return
    }
    guard Self.hasTeamSignature(bundle) else {
      service = nil
      unavailableReason = "Start at login requires a signed build of ibùdó."
      return
    }
    service = SMAppService.agent(plistName: plistName)
    unavailableReason = ""
  }

  var status: ServerLoginStatus {
    guard let service else { return .unavailable(unavailableReason) }
    switch service.status {
    case .enabled: return .enabled
    case .requiresApproval: return .requiresApproval
    // macOS reports notFound until the agent is registered for the first time.
    case .notRegistered, .notFound: return .notRegistered
    @unknown default: return .unavailable("macOS returned an unknown login agent status.")
    }
  }

  func register() throws { try service?.register() }
  func unregister() throws { try service?.unregister() }
  func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

  private static func hasTeamSignature(_ bundle: Bundle) -> Bool {
    var code: SecStaticCode?
    var information: CFDictionary?
    guard
      SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL, [], &code) == errSecSuccess,
      let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        == errSecSuccess
    else { return false }
    return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] is String
  }
}
