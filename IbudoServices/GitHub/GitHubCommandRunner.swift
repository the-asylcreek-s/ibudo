import Foundation
import IbudoCore

public struct GitHubCommandRequest: Sendable, Equatable {
  public let currentDirectory: String
  public let arguments: [String]
  public let environmentOverrides: [String: String]
  public let standardInput: Data?
  public let timeout: TimeInterval
  public let stdoutLimit: Int
  public let stderrLimit: Int

  public init(
    currentDirectory: String, arguments: [String],
    environmentOverrides: [String: String] = [:], standardInput: Data? = nil,
    timeout: TimeInterval, stdoutLimit: Int = 1_048_576, stderrLimit: Int = 65_536
  ) {
    self.currentDirectory = currentDirectory
    self.arguments = arguments
    self.environmentOverrides = environmentOverrides
    self.standardInput = standardInput
    self.timeout = timeout
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
  }
}

public enum GitHubCommandStartFailure: Sendable, Equatable {
  case executableMissing
  case launchFailed
  case environmentUnavailable
}

public struct GitHubCommandResult: Sendable, Equatable {
  public let stdout: Data
  public let stderr: Data
  public let exitCode: Int32
  public let commandSummary: String
  public let stdoutTruncated: Bool
  public let stderrTruncated: Bool
  public let timedOut: Bool
  public let cancelled: Bool
  public let didStart: Bool
  public let startFailure: GitHubCommandStartFailure?
  public let stdoutPreview: String
  public let stderrPreview: String

  public var succeeded: Bool {
    exitCode == 0 && !timedOut && !cancelled
  }

  public init(
    stdout: Data, stderr: Data, exitCode: Int32, commandSummary: String = "gh",
    stdoutTruncated: Bool = false, stderrTruncated: Bool = false,
    timedOut: Bool = false, cancelled: Bool = false, didStart: Bool = true,
    startFailure: GitHubCommandStartFailure? = nil,
    stdoutPreview: String = "", stderrPreview: String = ""
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.exitCode = exitCode
    self.commandSummary = commandSummary
    self.stdoutTruncated = stdoutTruncated
    self.stderrTruncated = stderrTruncated
    self.timedOut = timedOut
    self.cancelled = cancelled
    self.didStart = didStart
    self.startFailure = didStart ? nil : startFailure
    self.stdoutPreview = stdoutPreview
    self.stderrPreview = stderrPreview
  }
}

public protocol GitHubCommandRunning: Sendable {
  func run(_ request: GitHubCommandRequest) async -> GitHubCommandResult
}

public final class GitHubProcessCommandRunner: GitHubCommandRunning, @unchecked Sendable {
  private let processExecutor: GitProcessExecuting
  private let executableURL: URL?
  private let environmentResolver: any RepositoryEnvironmentResolving

  public init(
    processExecutor: GitProcessExecuting = GitFoundationProcessExecutor(),
    executableURL: URL? = nil,
    environmentResolver: any RepositoryEnvironmentResolving = RepositoryEnvironmentResolver()
  ) {
    self.processExecutor = processExecutor
    self.executableURL = executableURL
    self.environmentResolver = environmentResolver
  }

  public func run(_ request: GitHubCommandRequest) async -> GitHubCommandResult {
    let root = GitHubEnvironmentScope.current?.root ?? request.currentDirectory
    guard root.hasPrefix("/"), root != "/" else {
      return Self.environmentFailure()
    }
    if !GitHubEnvironmentScope.contains(root) {
      return await GitHubEnvironmentScope.withRoot(root) { await self.run(request) }
    }
    guard request.currentDirectory == "/"
      || GitRepositoryPath.canonicalRoot(request.currentDirectory) == root
    else { return Self.environmentFailure() }
    let resolved: [String: String]
    do {
      guard let snapshot = GitHubEnvironmentScope.current else { return Self.environmentFailure() }
      resolved = try await snapshot.environment(using: environmentResolver)
    } catch {
      return Self.environmentFailure(cancelled: Task.isCancelled)
    }
    guard let executableURL = executableURL ?? Self.findExecutable(
      searchPath: resolved["PATH"] ?? "", root: root)
    else {
      return GitHubCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 127, didStart: false,
        startFailure: .executableMissing)
    }
    let invocation = GitProcessInvocation(
      executableURL: executableURL,
      executableDisplayName: "gh",
      arguments: request.arguments,
      environment: Self.environment(base: resolved, overrides: request.environmentOverrides),
      currentDirectoryURL: URL(fileURLWithPath: root, isDirectory: true),
      standardInput: request.standardInput.map(GitProcessStandardInput.data) ?? .closed,
      timeout: request.timeout,
      stdoutLimit: request.stdoutLimit,
      stderrLimit: request.stderrLimit)
    let result = await processExecutor.run(invocation)
    let stdout = Self.bound(result.stdout, to: request.stdoutLimit)
    let stderr = Self.bound(result.stderr, to: request.stderrLimit)
    return GitHubCommandResult(
      stdout: stdout.data, stderr: stderr.data, exitCode: result.exitCode,
      stdoutTruncated: result.stdoutTruncated || stdout.truncated,
      stderrTruncated: result.stderrTruncated || stderr.truncated,
      timedOut: result.timedOut, cancelled: result.cancelled, didStart: result.didStart,
      startFailure: result.didStart ? nil : Self.startFailure(executableURL: executableURL))
  }

  private static func environment(
    base: [String: String], overrides: [String: String]
  ) -> [String: String] {
    var environment = base
    environment.merge(overrides) { _, override in override }
    environment["GH_PROMPT_DISABLED"] = "1"
    environment["GH_PAGER"] = "cat"
    environment["PAGER"] = "cat"
    environment["NO_COLOR"] = "1"
    environment["GH_NO_UPDATE_NOTIFIER"] = "1"
    environment.removeValue(forKey: "GH_REPO")
    environment.removeValue(forKey: "GH_DEBUG")
    environment.removeValue(forKey: "DEBUG")
    return environment
  }

  private static func findExecutable(searchPath: String, root: String) -> URL? {
    for entry in searchPath.split(separator: ":", omittingEmptySubsequences: false) {
      let directory = entry.hasPrefix("/")
        ? URL(fileURLWithPath: String(entry), isDirectory: true)
        : URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(String(entry))
      let candidate = directory.appendingPathComponent("gh")
      if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  private static func environmentFailure(cancelled: Bool = false) -> GitHubCommandResult {
    GitHubCommandResult(
      stdout: Data(), stderr: Data(), exitCode: 1, cancelled: cancelled,
      didStart: false, startFailure: .environmentUnavailable)
  }

  private static func startFailure(executableURL: URL) -> GitHubCommandStartFailure {
    FileManager.default.isExecutableFile(atPath: executableURL.path)
      ? .launchFailed : .executableMissing
  }

  private static func bound(_ data: Data, to limit: Int) -> (data: Data, truncated: Bool) {
    guard data.count > limit else { return (data, false) }
    return (Data(data.prefix(max(limit, 0))), true)
  }
}
