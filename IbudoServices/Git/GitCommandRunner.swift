import Darwin
import Foundation
import IbudoCore
import os

public struct GitCommandRequest: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let arguments: [String]
  public let environmentOverrides: [String: String]
  public let environmentSnapshot: [String: String]?
  public let standardInput: GitProcessStandardInput
  public let timeout: TimeInterval
  public let requestID: GitRequestID
  public let stdoutLimit: Int
  public let stderrLimit: Int

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    arguments: [String],
    environmentOverrides: [String: String] = [:],
    environmentSnapshot: [String: String]? = nil,
    standardInput: GitProcessStandardInput = .inherit,
    timeout: TimeInterval,
    requestID: GitRequestID,
    stdoutLimit: Int = 1_048_576,
    stderrLimit: Int = 65_536
  ) {
    self.repositoryID = repositoryID ?? GitRepositoryID(root: repoRoot)
    self.repoRoot = self.repositoryID.root
    self.arguments = arguments
    self.environmentOverrides = environmentOverrides
    self.environmentSnapshot = environmentSnapshot
    self.standardInput = standardInput
    self.timeout = timeout
    self.requestID = requestID
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
  }
}

public struct GitCommandResult: Sendable, Equatable {
  public static let maxPreviewLength = 512
  fileprivate static let maxPreviewBytes = 2_048

  public let stdout: Data
  public let stderr: Data
  public let exitCode: Int32
  public let commandSummary: String
  public let stdoutTruncated: Bool
  public let stderrTruncated: Bool
  public let timedOut: Bool
  public let cancelled: Bool
  public let didStart: Bool
  public let outcomeUncertain: Bool
  public let stdoutPreview: String
  public let stderrPreview: String

  public var succeeded: Bool {
    exitCode == 0 && timedOut == false && cancelled == false && outcomeUncertain == false
  }

  public init(
    stdout: Data,
    stderr: Data,
    exitCode: Int32,
    commandSummary: String,
    stdoutTruncated: Bool = false,
    stderrTruncated: Bool = false,
    timedOut: Bool = false,
    cancelled: Bool = false,
    didStart: Bool = true,
    outcomeUncertain: Bool = false,
    stdoutPreview: String = "",
    stderrPreview: String = ""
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
    self.outcomeUncertain = outcomeUncertain
    self.stdoutPreview = stdoutPreview
    self.stderrPreview = stderrPreview
  }

  public static func succeeded(
    stdout: Data,
    stderr: Data,
    redactedSecrets: [String] = []
  ) -> GitCommandResult {
    GitCommandResult(
      stdout: stdout,
      stderr: stderr,
      exitCode: 0,
      commandSummary: "git",
      stdoutPreview: Self.preview(stdout, secrets: redactedSecrets),
      stderrPreview: Self.preview(stderr, secrets: redactedSecrets)
    )
  }

  public static func failed(
    exitCode: Int32,
    stdout: Data,
    stderr: Data,
    redactedSecrets: [String] = []
  ) -> GitCommandResult {
    GitCommandResult(
      stdout: stdout,
      stderr: stderr,
      exitCode: exitCode,
      commandSummary: "git",
      stdoutPreview: Self.preview(stdout, secrets: redactedSecrets),
      stderrPreview: Self.preview(stderr, secrets: redactedSecrets)
    )
  }

  fileprivate static func preview(_ data: Data, secrets: [String]) -> String {
    // Only the head survives `maxPreviewLength`, so skip decoding and redacting the rest. The slice
    // leaves room for redaction to shorten a secret; a cut scalar becomes a replacement character.
    let string = String(decoding: data.prefix(maxPreviewBytes), as: UTF8.self)
    return redact(string, secrets: secrets, maxLength: maxPreviewLength)
  }

  fileprivate static func redact(_ string: String, secrets: [String], maxLength: Int) -> String {
    GitDiagnosticText.commandText(string, secrets: secrets, maxLength: maxLength)
  }
}

public protocol GitCommandRunning: Sendable {
  var boundRepositoryID: GitRepositoryID? { get }
  var usesServerRepositoryPaths: Bool { get }
  func repositoryID(forRoot root: String) -> GitRepositoryID
  func run(_ request: GitCommandRequest) async -> GitCommandResult
  func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult
}

extension GitCommandRunning {
  public var boundRepositoryID: GitRepositoryID? { nil }
  public var usesServerRepositoryPaths: Bool { false }

  public func repositoryID(forRoot root: String) -> GitRepositoryID {
    if let boundRepositoryID, GitRepositoryPath.lexicalRoot(root) == boundRepositoryID.root {
      return boundRepositoryID
    }
    if usesServerRepositoryPaths { return GitRepositoryID(serverCanonicalRoot: root) }
    return GitRepositoryID(root: root, endpoint: boundRepositoryID?.endpoint ?? .local)
  }

  public func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    await run(request)
  }
}

public enum GitProcessStandardInput: Sendable, Equatable {
  case inherit
  case closed
  case data(Data)
}

public struct GitProcessInvocation: Sendable, Equatable {
  public let executableURL: URL
  public let executableDisplayName: String
  public let arguments: [String]
  public let environment: [String: String]
  public let currentDirectoryURL: URL?
  public let standardInput: GitProcessStandardInput
  public let timeout: TimeInterval
  public let terminationGraceInterval: TimeInterval
  public let allowsChildProcesses: Bool
  public let stdoutLimit: Int
  public let stderrLimit: Int

  public init(
    executableURL: URL,
    executableDisplayName: String = "git",
    arguments: [String],
    environment: [String: String],
    currentDirectoryURL: URL? = nil,
    standardInput: GitProcessStandardInput = .inherit,
    timeout: TimeInterval,
    terminationGraceInterval: TimeInterval = 0.5,
    allowsChildProcesses: Bool = true,
    stdoutLimit: Int,
    stderrLimit: Int
  ) {
    self.executableURL = executableURL
    self.executableDisplayName = executableDisplayName
    self.arguments = arguments
    self.environment = environment
    self.currentDirectoryURL = currentDirectoryURL
    self.standardInput = standardInput
    self.timeout = timeout
    self.terminationGraceInterval = terminationGraceInterval
    self.allowsChildProcesses = allowsChildProcesses
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
  }
}

public struct GitProcessExecutionResult: Sendable, Equatable {
  public let stdout: Data
  public let stderr: Data
  public let exitCode: Int32
  public let timedOut: Bool
  public let cancelled: Bool
  public let didStart: Bool
  public let stdoutTruncated: Bool
  public let stderrTruncated: Bool

  public init(
    stdout: Data,
    stderr: Data,
    exitCode: Int32,
    timedOut: Bool,
    cancelled: Bool = false,
    didStart: Bool = true,
    stdoutTruncated: Bool = false,
    stderrTruncated: Bool = false
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.exitCode = exitCode
    self.timedOut = timedOut
    self.cancelled = cancelled
    self.didStart = didStart
    self.stdoutTruncated = stdoutTruncated
    self.stderrTruncated = stderrTruncated
  }
}

public protocol GitProcessExecuting: Sendable {
  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult
  func run(
    _ invocation: GitProcessInvocation, onStart: @escaping @Sendable () -> Void
  ) async -> GitProcessExecutionResult
}

extension GitProcessExecuting {
  public func run(
    _ invocation: GitProcessInvocation, onStart: @escaping @Sendable () -> Void
  ) async -> GitProcessExecutionResult {
    await run(invocation)
  }
}

public final class GitProcessCommandRunner: GitCommandRunning, @unchecked Sendable {
  private let processExecutor: GitProcessExecuting
  private let gitExecutableURL: URL

  public init(
    processExecutor: GitProcessExecuting = GitFoundationProcessExecutor(),
    gitExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/git")
  ) {
    self.processExecutor = processExecutor
    self.gitExecutableURL = gitExecutableURL
  }

  public func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  public func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    guard request.repositoryID.endpoint == .local else {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "git", didStart: false)
    }
    let readOnly = Self.readsWithoutTransport(request.arguments)
    var arguments = Self.machineReadableArguments(repoRoot: request.repoRoot)
    var environment = Self.machineReadableEnvironment(
      overrides: request.environmentOverrides, snapshot: request.environmentSnapshot)
    var commandArguments = request.arguments
    var resolvedLauncherGitURL: URL?? = nil
    if readOnly {
      if let foundationExecutor = processExecutor as? GitFoundationProcessExecutor {
        let resolution = await foundationExecutor.resolveLauncherGitURL(
          for: gitExecutableURL, environment: environment, currentDirectoryURL: nil)
        if resolution.cancelled {
          return cancelledResult(request: request)
        }
        resolvedLauncherGitURL = .some(resolution.url)
      }
      environment["GIT_NO_LAZY_FETCH"] = "1"
      arguments += [
        "--no-pager", "-c", "log.showSignature=false", "-c", "core.hooksPath=/dev/null",
        "-c", "status.submoduleSummary=false", "-c", "diff.submodule=short",
      ]
      if commandArguments.first == "--literal-pathspecs" {
        arguments.append("--literal-pathspecs")
        commandArguments.removeFirst()
      }
      switch commandArguments.first {
      case "status", "diff":
        let filtered = await environmentWithoutFilters(
          repoRoot: request.repoRoot, arguments: arguments, environment: environment,
          timeout: request.timeout, resolvedLauncherGitURL: resolvedLauncherGitURL)
        if filtered.cancelled {
          return cancelledResult(request: request)
        }
        environment = filtered.environment
        // Git uses a child status process to inspect a submodule's working tree.
        commandArguments.insert("--ignore-submodules=dirty", at: 1)
      case "stash":
        if commandArguments[1] == "list" {
          // Match only refs/stash, including an empty result when the ref is absent.
          // Git's stash list forks a separate git log process.
          commandArguments = ["log", "-g", "--first-parent"] + commandArguments.dropFirst(2)
            + ["--glob=refs/stas[h]", "--"]
        } else {
          commandArguments.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 2)
        }
      default:
        break
      }
      if ["diff", "show", "log"].contains(commandArguments.first ?? "") {
        commandArguments.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 1)
      }
    }
    let invocation = GitProcessInvocation(
      executableURL: gitExecutableURL,
      arguments: arguments + commandArguments,
      environment: environment,
      standardInput: request.standardInput,
      timeout: request.timeout,
      allowsChildProcesses: !readOnly,
      stdoutLimit: request.stdoutLimit,
      stderrLimit: request.stderrLimit
    )
    let processResult: GitProcessExecutionResult
    if let foundationExecutor = processExecutor as? GitFoundationProcessExecutor,
      resolvedLauncherGitURL != nil
    {
      processResult = await foundationExecutor.run(
        invocation, resolvedLauncherGitURL: resolvedLauncherGitURL, onStart: onStart)
    } else {
      processResult = await processExecutor.run(invocation, onStart: onStart)
    }
    let boundedStdout = Self.bound(processResult.stdout, limit: request.stdoutLimit)
    let boundedStderr = Self.bound(processResult.stderr, limit: request.stderrLimit)
    let secrets =
      Array(request.environmentOverrides.values)
      + Array(request.environmentSnapshot?.values ?? [:].values)
    let commandSummary = Self.commandSummary(request: request, secrets: secrets)

    return GitCommandResult(
      stdout: boundedStdout.data,
      stderr: boundedStderr.data,
      exitCode: processResult.exitCode,
      commandSummary: commandSummary,
      stdoutTruncated: processResult.stdoutTruncated || boundedStdout.truncated,
      stderrTruncated: processResult.stderrTruncated || boundedStderr.truncated,
      timedOut: processResult.timedOut,
      cancelled: processResult.cancelled,
      didStart: processResult.didStart,
      stdoutPreview: Self.preview(boundedStdout.data, secrets: secrets),
      stderrPreview: Self.preview(boundedStderr.data, secrets: secrets)
    )
  }

  private static func readsWithoutTransport(_ arguments: [String]) -> Bool {
    let args = arguments.first == "--literal-pathspecs" ? Array(arguments.dropFirst()) : arguments
    switch args.first {
    case "cat-file", "check-attr", "check-ref-format", "diff", "for-each-ref", "log",
      "ls-files", "ls-tree", "merge-base", "rev-list", "rev-parse", "show", "show-ref", "status":
      return true
    case "config":
      return args.count == 3 && args[1] == "--get" && !args[2].hasPrefix("-")
    case "hash-object":
      return args == ["hash-object", "-t", "tree", "/dev/null"]
        || (args.count >= 4 && args.starts(with: ["hash-object", "--no-filters", "--"]))
    case "ls-remote":
      return args.count >= 3 && args[1] == "--get-url" && hasSingleOperand(args)
    case "remote":
      return args == ["remote"] || args == ["remote", "-v"]
        || (args.count >= 3 && args[1] == "get-url" && hasSingleOperand(args))
    case "stash":
      return args.count >= 2 && (args[1] == "list" || args[1] == "show")
    case "symbolic-ref":
      return args.count >= 2 && !(args.last?.hasPrefix("-") ?? true)
        && args.dropFirst().dropLast().allSatisfy { ["--quiet", "-q", "--short"].contains($0) }
    default:
      return false
    }
  }

  private static func hasSingleOperand(_ args: [String]) -> Bool {
    (args.count == 3 && !args[2].isEmpty && !args[2].hasPrefix("-"))
      || (args.count == 4 && args[2] == "--" && !args[3].isEmpty)
  }

  private func cancelledResult(request: GitCommandRequest) -> GitCommandResult {
    let secrets =
      Array(request.environmentOverrides.values)
      + Array(request.environmentSnapshot?.values ?? [:].values)
    return GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: -1,
      commandSummary: Self.commandSummary(request: request, secrets: secrets),
      cancelled: true, didStart: false)
  }

  private func environmentWithoutFilters(
    repoRoot: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
    resolvedLauncherGitURL: URL??
  ) async -> (environment: [String: String], cancelled: Bool) {
    // `git config` reads GIT_CONFIG while `git status`/`git diff` ignore it; strip it from the probe.
    var probeEnvironment = environment
    probeEnvironment.removeValue(forKey: "GIT_CONFIG")
    let resolvedGitURL = resolvedLauncherGitURL ?? nil
    let cacheSignature =
      (processExecutor is GitFoundationProcessExecutor)
      ? GitFilterDriverCache.signature(
        repoRoot: repoRoot, environment: probeEnvironment, resolvedGitURL: resolvedGitURL)
      : nil
    let sortedDrivers: [String]
    if let cacheSignature,
      let cached = GitFilterDriverCache.lookup(repoRoot: repoRoot, signature: cacheSignature)
    {
      sortedDrivers = cached
    } else {
      let probeInvocation = GitProcessInvocation(
        executableURL: gitExecutableURL,
        arguments: arguments + [
          "config", "--null", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|smudge|process|required)$",
        ],
        environment: probeEnvironment, standardInput: .closed, timeout: timeout,
        allowsChildProcesses: false, stdoutLimit: 65_536, stderrLimit: 4_096)
      let result: GitProcessExecutionResult
      if let foundationExecutor = processExecutor as? GitFoundationProcessExecutor,
        resolvedLauncherGitURL != nil
      {
        result = await foundationExecutor.run(
          probeInvocation, resolvedLauncherGitURL: resolvedLauncherGitURL, onStart: {})
      } else {
        result = await processExecutor.run(probeInvocation)
      }
      if result.cancelled {
        return (environment, true)
      }
      let storeIfUnchanged: ([String]) -> Void = { drivers in
        guard let cacheSignature,
          GitFilterDriverCache.signature(
            repoRoot: repoRoot, environment: probeEnvironment, resolvedGitURL: resolvedGitURL
          ) == cacheSignature
        else { return }
        GitFilterDriverCache.store(repoRoot: repoRoot, signature: cacheSignature, drivers: drivers)
      }
      if result.exitCode == 1, !result.stdoutTruncated, !result.timedOut {
        storeIfUnchanged([])
        return (environment, false)
      }
      guard result.exitCode == 0, !result.stdoutTruncated, !result.timedOut
      else { return (environment, false) }
      let drivers = Set(result.stdout.split(separator: 0).compactMap { key -> String? in
        guard let name = String(data: key, encoding: .utf8), name.hasPrefix("filter."),
              let separator = name.lastIndex(of: ".")
        else { return nil }
        return String(name[..<separator])
      })
      sortedDrivers = drivers.sorted()
      storeIfUnchanged(sortedDrivers)
    }
    let overrides = [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")]
    let configuredCount = environment["GIT_CONFIG_COUNT"] ?? ""
    guard !sortedDrivers.isEmpty,
          let count = Int(configuredCount.isEmpty ? "0" : configuredCount),
          count >= 0, count <= Int.max - sortedDrivers.count * overrides.count
    else { return (environment, false) }

    // Key/value pairs also accept driver names containing "=".
    var environment = environment
    var index = count
    for driver in sortedDrivers {
      for (setting, value) in overrides {
        environment["GIT_CONFIG_KEY_\(index)"] = "\(driver).\(setting)"
        environment["GIT_CONFIG_VALUE_\(index)"] = value
        index += 1
      }
    }
    environment["GIT_CONFIG_COUNT"] = String(index)
    return (environment, false)
  }

  private static func machineReadableArguments(repoRoot: String) -> [String] {
    [
      "-C", repoRoot, "-c", "color.ui=false", "-c", "core.pager=cat", "-c",
      "diff.external=", "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit",
    ]
  }

  private static func machineReadableEnvironment(
    overrides: [String: String], snapshot: [String: String]?
  ) -> [String: String] {
    var environment = snapshot ?? ProcessInfo.processInfo.environment
    environment.merge(overrides) { _, override in override }
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_PAGER"] = "cat"
    environment["PAGER"] = "cat"
    environment["NO_COLOR"] = "1"
    environment.removeValue(forKey: "GIT_EXTERNAL_DIFF")
    Self.gitRepositoryScopeEnvironmentKeys.forEach { environment.removeValue(forKey: $0) }
    return environment
  }

  private static func commandSummary(request: GitCommandRequest, secrets: [String]) -> String {
    GitDiagnosticText.commandSummary(
      repoRoot: request.repoRoot,
      arguments: request.arguments,
      secrets: secrets
    )
  }

  private static func preview(_ data: Data, secrets: [String]) -> String {
    GitCommandResult.preview(data, secrets: secrets)
  }

  private static func bound(_ data: Data, limit: Int) -> (data: Data, truncated: Bool) {
    guard data.count > limit else {
      return (data, false)
    }
    return (data.prefix(limit), true)
  }

  private static let gitRepositoryScopeEnvironmentKeys: Set<String> = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_COMMON_DIR",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_CEILING_DIRECTORIES",
  ]
}

public final class GitFoundationProcessExecutor: GitProcessExecuting, @unchecked Sendable {
  private static let readConcurrencyLimiter = GitReadConcurrencyLimiter(
    limit: max(6, min(12, ProcessInfo.processInfo.activeProcessorCount))
  )
  private static let cachedToolchainGitURL = OSAllocatedUnfairLock<URL??>(initialState: nil)
  private static let developerDirGitCache = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])

  public init() {}

  public func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    await run(invocation, resolvedLauncherGitURL: nil, onStart: {})
  }

  public func run(
    _ invocation: GitProcessInvocation, onStart: @escaping @Sendable () -> Void
  ) async -> GitProcessExecutionResult {
    await run(invocation, resolvedLauncherGitURL: nil, onStart: onStart)
  }

  func run(
    _ invocation: GitProcessInvocation,
    resolvedLauncherGitURL: URL??,
    onStart: @escaping @Sendable () -> Void
  ) async -> GitProcessExecutionResult {
    let limitedRead = !invocation.allowsChildProcesses
    if limitedRead {
      guard await Self.readConcurrencyLimiter.acquire() else {
        return GitProcessExecutionResult(
          stdout: Data(), stderr: Data(), exitCode: -1, timedOut: false, cancelled: true,
          didStart: false)
      }
    }
    let processBox = GitProcessBox()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // Process polling and pipe drains must not occupy Swift's cooperative workers.
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            returning: Self.runProcess(
              invocation, resolvedLauncherGitURL: resolvedLauncherGitURL,
              processBox: processBox, onStart: onStart))
        }
      }
    } onCancel: {
      processBox.terminate()
    }
    if limitedRead {
      await Self.readConcurrencyLimiter.release()
    }
    return result
  }

  func resolveLauncherGitURL(
    for executableURL: URL, environment: [String: String], currentDirectoryURL: URL?
  ) async -> (url: URL?, cancelled: Bool) {
    guard executableURL.path == "/usr/bin/git" else { return (executableURL, false) }
    if let cached = Self.cachedLauncherGitURL(environment: environment) {
      return (cached, false)
    }
    guard await Self.readConcurrencyLimiter.acquire() else { return (nil, true) }
    let processBox = GitProcessBox()
    let resolved: (url: URL?, cancelled: Bool) = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          let url = Self.launcherGitURL(
            environment: environment, currentDirectoryURL: currentDirectoryURL,
            processBox: processBox)
          continuation.resume(returning: (url, processBox.cancelled))
        }
      }
    } onCancel: {
      processBox.terminate()
    }
    await Self.readConcurrencyLimiter.release()
    return resolved
  }

  private static func cachedLauncherGitURL(environment: [String: String]) -> URL?? {
    if environment["DEVELOPER_DIR"] == nil {
      guard let url = cachedToolchainGitURL.withLock({ $0 }) ?? nil,
        FileManager.default.isExecutableFile(atPath: url.path)
      else { return nil }
      return .some(url)
    }
    guard let canonical = canonicalCacheableDeveloperDir(from: environment),
      let cached = developerDirGitCache.withLock({ $0[canonical] }),
      FileManager.default.isExecutableFile(atPath: cached.path)
    else { return nil }
    return .some(cached)
  }

  private static func canonicalCacheableDeveloperDir(from environment: [String: String]) -> String? {
    guard let developerDir = environment["DEVELOPER_DIR"],
      developerDir.hasPrefix("/"),
      environment["TOOLCHAINS"] == nil,
      environment["SDKROOT"] == nil,
      let resolvedPtr = realpath(developerDir, nil)
    else { return nil }
    defer { free(resolvedPtr) }
    let canonical = String(cString: resolvedPtr)
    guard canonical.hasPrefix("/"),
      !canonical.hasPrefix("/var/folders/"),
      !canonical.hasPrefix("/tmp/"),
      !canonical.hasPrefix("/private/tmp/")
    else { return nil }
    var st = stat()
    guard stat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
    return canonical
  }

  private static func resolveToolchainGitURL(processBox: GitProcessBox) -> URL? {
    if let url = cachedToolchainGitURL.withLock({ $0 }) ?? nil,
      FileManager.default.isExecutableFile(atPath: url.path)
    {
      return url
    }
    if processBox.cancelled { return nil }
    // /usr/bin/git may fork xcodebuild to locate Git. Resolve the active toolchain first.
    let subBox = GitProcessBox()
    processBox.attachChild(subBox)
    defer { processBox.detachChild(subBox) }
    let selection = runProcess(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/xcode-select"),
        executableDisplayName: "xcode-select", arguments: ["-p"],
        environment: ProcessInfo.processInfo.environment, currentDirectoryURL: URL(fileURLWithPath: "/"),
        standardInput: .closed, timeout: 3, stdoutLimit: 4_096, stderrLimit: 1_024),
      resolvedLauncherGitURL: nil, processBox: subBox, onStart: {})
    guard !selection.cancelled else { return nil }
    let resolved: URL?
    if selection.exitCode == 0, !selection.stdoutTruncated,
      let directory = String(data: selection.stdout, encoding: .utf8)?
        .trimmingCharacters(in: .newlines), directory.hasPrefix("/")
    {
      let git = URL(fileURLWithPath: directory).appendingPathComponent("usr/bin/git")
      resolved = FileManager.default.isExecutableFile(atPath: git.path) ? git : nil
    } else {
      resolved = nil
    }
    // A missing git is not cached: installing it must be picked up without a restart.
    if let resolved { cachedToolchainGitURL.withLock { $0 = .some(resolved) } }
    return resolved
  }

  /// Asks xcrun which Git /usr/bin/git would run for this request's DEVELOPER_DIR.
  /// Returns nil when xcrun rejects it, so the read fails the way a mutation would.
  static func launcherGitURL(for invocation: GitProcessInvocation) -> URL? {
    launcherGitURL(
      environment: invocation.environment,
      currentDirectoryURL: invocation.currentDirectoryURL,
      processBox: GitProcessBox())
  }

  private static func launcherGitURL(
    environment: [String: String], currentDirectoryURL: URL?, processBox: GitProcessBox
  ) -> URL? {
    if environment["DEVELOPER_DIR"] == nil {
      return resolveToolchainGitURL(processBox: processBox)
    }
    let canonical = canonicalCacheableDeveloperDir(from: environment)
    if let canonical, let cached = developerDirGitCache.withLock({ $0[canonical] }),
      FileManager.default.isExecutableFile(atPath: cached.path)
    {
      return cached
    }
    if processBox.cancelled { return nil }
    let subBox = GitProcessBox()
    processBox.attachChild(subBox)
    defer { processBox.detachChild(subBox) }
    let lookup = runProcess(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
        executableDisplayName: "xcrun", arguments: ["--find", "git"],
        environment: environment, currentDirectoryURL: currentDirectoryURL,
        standardInput: .closed, timeout: 10, stdoutLimit: 4_096, stderrLimit: 1_024),
      resolvedLauncherGitURL: nil, processBox: subBox, onStart: {})
    guard lookup.exitCode == 0, !lookup.stdoutTruncated, !lookup.cancelled,
      let path = String(data: lookup.stdout, encoding: .utf8)?.trimmingCharacters(in: .newlines),
      path.hasPrefix("/")
    else { return nil }
    let resolved = URL(fileURLWithPath: path)
    if let canonical, FileManager.default.isExecutableFile(atPath: resolved.path) {
      developerDirGitCache.withLock { $0[canonical] = resolved }
    }
    return resolved
  }

  private static func runProcess(
    _ invocation: GitProcessInvocation,
    resolvedLauncherGitURL: URL??,
    processBox: GitProcessBox,
    onStart: @escaping @Sendable () -> Void
  ) -> GitProcessExecutionResult {
    guard FileManager.default.isExecutableFile(atPath: invocation.executableURL.path) else {
      return GitProcessExecutionResult(
        stdout: Data(),
        stderr: Data("\(invocation.executableDisplayName) executable is unavailable".utf8),
        exitCode: 127,
        timedOut: false,
        didStart: false
      )
    }

    let process = Process()
    if invocation.allowsChildProcesses {
      process.executableURL = invocation.executableURL
      process.arguments = invocation.arguments
    } else {
      // Enforce this at execution time even if repository config changed after inspection.
      // Git's run-command implementation uses fork for external commands.
      let executable: URL
      if invocation.executableURL.path == "/usr/bin/git" {
        if let preResolved = resolvedLauncherGitURL {
          executable = preResolved ?? invocation.executableURL
        } else {
          executable = Self.launcherGitURL(
            environment: invocation.environment,
            currentDirectoryURL: invocation.currentDirectoryURL,
            processBox: processBox) ?? invocation.executableURL
          if processBox.cancelled {
            return GitProcessExecutionResult(
              stdout: Data(), stderr: Data(), exitCode: -1, timedOut: false, cancelled: true,
              didStart: false)
          }
        }
      } else {
        executable = invocation.executableURL
      }
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      process.arguments = [
        "-p", "(version 1) (allow default) (deny process-fork)", executable.path,
      ] + invocation.arguments
    }
    process.environment = invocation.environment
    process.currentDirectoryURL = invocation.currentDirectoryURL
    let inputPipe: Pipe?
    let inputWriter: GitInputWriter?
    switch invocation.standardInput {
    case .inherit:
      inputPipe = nil
      inputWriter = nil
    case .closed:
      inputPipe = Pipe()
      inputWriter = nil
      process.standardInput = inputPipe
    case .data(let input):
      inputPipe = Pipe()
      inputWriter = inputPipe.map { GitInputWriter(data: input, handle: $0.fileHandleForWriting) }
      process.standardInput = inputPipe
    }
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    let stdoutCollector = GitBoundedOutputCollector(limit: invocation.stdoutLimit)
    let stderrCollector = GitBoundedOutputCollector(limit: invocation.stderrLimit)
    let outputDrains = GitOutputDrains(
      stdout: stdoutPipe.fileHandleForReading,
      stderr: stderrPipe.fileHandleForReading,
      stdoutCollector: stdoutCollector,
      stderrCollector: stderrCollector
    )

    process.terminationHandler = { _ in
      processBox.markExited()
    }

    do {
      try process.run()
      processBox.set(process)
      onStart()
      outputDrains.start()
      inputWriter?.start()
      if inputWriter == nil { inputPipe?.fileHandleForWriting.closeFile() }
    } catch {
      process.terminationHandler = nil
      return GitProcessExecutionResult(
        stdout: Data(),
        stderr: Data("\(invocation.executableDisplayName) process failed to start".utf8),
        exitCode: 127,
        timedOut: false,
        didStart: false
      )
    }

    let deadline = Date().addingTimeInterval(invocation.timeout)
    while !processBox.exited && process.isRunning && processBox.cancelled == false {
      if deadline.timeIntervalSinceNow <= 0 { break }
      processBox.waitForWake(until: deadline)
    }

    if !processBox.exited && process.isRunning {
      terminate(process, graceInterval: invocation.terminationGraceInterval, processBox: processBox)
      if processBox.exited || !process.isRunning {
        process.waitUntilExit()
      }
      inputWriter?.finish()
      let output = outputDrains.finish()
      return GitProcessExecutionResult(
        stdout: output.stdout.data,
        stderr: output.stderr.data,
        exitCode: process.terminationStatus,
        timedOut: processBox.cancelled == false,
        cancelled: processBox.cancelled,
        stdoutTruncated: output.stdout.truncated,
        stderrTruncated: output.stderr.truncated
      )
    }

    process.waitUntilExit()
    inputWriter?.finish()
    let output = outputDrains.finish()
    return GitProcessExecutionResult(
      stdout: output.stdout.data,
      stderr: output.stderr.data,
      exitCode: process.terminationStatus,
      timedOut: false,
      cancelled: processBox.cancelled,
      stdoutTruncated: output.stdout.truncated,
      stderrTruncated: output.stderr.truncated
    )
  }

  private static func terminate(
    _ process: Process, graceInterval: TimeInterval, processBox: GitProcessBox
  ) {
    process.terminate()
    waitForExit(process, until: Date().addingTimeInterval(graceInterval), processBox: processBox)
    if !processBox.exited && process.isRunning {
      kill(process.processIdentifier, SIGKILL)
      waitForExit(process, until: Date().addingTimeInterval(1), processBox: processBox)
    }
  }

  private static func waitForExit(
    _ process: Process, until deadline: Date, processBox: GitProcessBox
  ) {
    while !processBox.exited && process.isRunning {
      if deadline.timeIntervalSinceNow <= 0 { break }
      processBox.waitForExit(until: deadline)
    }
  }
}

extension StringProtocol {
  fileprivate func prefixString(_ maxLength: Int) -> String {
    String(prefix(maxLength))
  }
}
