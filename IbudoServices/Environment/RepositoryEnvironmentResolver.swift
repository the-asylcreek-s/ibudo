import Darwin
import Foundation

public protocol RepositoryEnvironmentResolving: Sendable {
  func resolve(root: String) async throws -> [String: String]
}

/// Failures intentionally contain no shell output, paths, or environment values.
public enum RepositoryEnvironmentError: Error, Equatable, Sendable {
  case invalidRoot
  case unsupportedShell
  case baselineFailed
  case captureFailed
  case timedOut
  case cancelled
}

public struct RepositoryEnvironmentResolver: RepositoryEnvironmentResolving {
  struct Account: Sendable {
    let name: String
    let home: String
    let shell: String
  }

  static let sessionKeys = [
    "PATH", "ZDOTDIR", "GH_CONFIG_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
    "XDG_CACHE_HOME", "XDG_STATE_HOME", "XDG_RUNTIME_DIR", "XDG_CONFIG_DIRS", "XDG_DATA_DIRS",
    "SSH_AUTH_SOCK", "LANG", "LANGUAGE", "LC_ALL", "LC_CTYPE", "LC_COLLATE", "LC_MESSAGES",
    "LC_MONETARY", "LC_NUMERIC", "LC_TIME", "TZ", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
    "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE",
    "SSL_CERT_DIR", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS", "GH_TOKEN", "GITHUB_TOKEN",
    "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN",
  ]

  private let account: @Sendable () throws -> Account
  private let session: (@Sendable () throws -> [String: String])?
  private let timeout: Duration

  public init() {
    account = { try Self.loginAccount() }
    session = nil
    timeout = .seconds(15)
  }

  init(
    account: @escaping @Sendable () throws -> Account,
    session: @escaping @Sendable () throws -> [String: String],
    timeout: Duration = .seconds(5)
  ) {
    self.account = account
    self.session = session
    self.timeout = timeout
  }

  public func resolve(root: String) async throws -> [String: String] {
    guard root.hasPrefix("/"), !root.utf8.contains(0) else {
      throw RepositoryEnvironmentError.invalidRoot
    }
    let cancellation = RepositoryEnvironmentCancellation()
    let process = RepositoryEnvironmentProcess(deadline: .now.advanced(by: timeout), cancellation: cancellation)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          do { continuation.resume(returning: try resolve(root: root, process: process)) }
          catch let error as RepositoryEnvironmentError { continuation.resume(throwing: error) }
          catch { continuation.resume(throwing: RepositoryEnvironmentError.baselineFailed) }
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  private func resolve(root: String, process: RepositoryEnvironmentProcess) throws -> [String: String] {
    try process.check()
    let user = try account()
    guard user.home.hasPrefix("/"), user.shell.hasPrefix("/"), !user.name.isEmpty else {
      throw RepositoryEnvironmentError.baselineFailed
    }
    let script = try Self.script(shell: user.shell, root: root)
    var baseline = [
      "HOME": user.home, "USER": user.name, "LOGNAME": user.name, "SHELL": user.shell,
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb",
      "TMPDIR": try Self.temporaryDirectory(),
    ]
    let configured: [String: String]
    if let session { configured = try session() }
    else {
      var values: [String: String] = [:]
      for key in Self.sessionKeys {
        let result = try process.run(
          executable: "/bin/launchctl", arguments: ["getenv", key],
          environment: baseline, directory: user.home, limit: 128 * 1024)
        guard result.status == 0 else { throw RepositoryEnvironmentError.baselineFailed }
        guard var value = String(data: result.data, encoding: .utf8) else {
          throw RepositoryEnvironmentError.baselineFailed
        }
        if value.hasSuffix("\n") { value.removeLast() }
        if !value.isEmpty { values[key] = value }
      }
      configured = values
    }
    for key in Self.sessionKeys {
      if let value = configured[key], !value.utf8.contains(0) { baseline[key] = value }
    }
    // Interactive shells can close descriptors above 2. Stdin carries capture only.
    let result = try process.run(
      executable: user.shell, arguments: ["-l", "-i", "-c", script],
      environment: baseline, directory: user.home, captureDescriptor: STDIN_FILENO)
    guard result.status == 0 else { throw RepositoryEnvironmentError.captureFailed }
    return try Self.decode(result.data)
  }

  static func decode(_ data: Data) throws -> [String: String] {
    guard !data.isEmpty, data.last == 0 else { throw RepositoryEnvironmentError.captureFailed }
    var environment: [String: String] = [:]
    for entry in data.dropLast().split(separator: 0, omittingEmptySubsequences: false) {
      guard let text = String(bytes: entry, encoding: .utf8),
        let separator = text.firstIndex(of: "="), separator != text.startIndex
      else { throw RepositoryEnvironmentError.captureFailed }
      environment[String(text[..<separator])] = String(text[text.index(after: separator)...])
    }
    return environment
  }

  private static func script(shell: String, root: String) throws -> String {
    let quoted = "'" + root.replacingOccurrences(of: "'", with: "'\\''") + "'"
    switch URL(fileURLWithPath: shell).lastPathComponent {
    case "zsh":
      return """
        builtin cd -- \(quoted) || exit 71
        if (( $+functions[precmd] )); then precmd; fi
        for ibudo_hook in "${precmd_functions[@]}"; do "$ibudo_hook"; done
        unset ibudo_hook
        exec /usr/bin/env -0 >&0
        """
    case "bash":
      return """
        builtin cd -- \(quoted) || exit 71
        for ibudo_hook in "${PROMPT_COMMAND[@]}"; do eval "$ibudo_hook"; done
        unset ibudo_hook
        exec /usr/bin/env -0 >&0
        """
    case "fish":
      return """
        builtin cd -- \(quoted); or exit 71
        emit fish_prompt
        if functions -q fish_prompt; fish_prompt; end
        exec /usr/bin/env -0 >&0
        """
    default: throw RepositoryEnvironmentError.unsupportedShell
    }
  }

  private static func temporaryDirectory() throws -> String {
    let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
    guard length > 1 else { throw RepositoryEnvironmentError.baselineFailed }
    var buffer = [CChar](repeating: 0, count: length)
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) == length else {
      throw RepositoryEnvironmentError.baselineFailed
    }
    return String(cString: buffer)
  }

  private static func loginAccount() throws -> Account {
    var record = passwd()
    var pointer: UnsafeMutablePointer<passwd>?
    var buffer = [CChar](repeating: 0, count: 16_384)
    let result = getpwuid_r(getuid(), &record, &buffer, buffer.count, &pointer)
    guard result == 0, pointer != nil, let name = record.pw_name,
      let home = record.pw_dir, let shell = record.pw_shell
    else { throw RepositoryEnvironmentError.baselineFailed }
    return Account(name: String(cString: name), home: String(cString: home), shell: String(cString: shell))
  }
}
