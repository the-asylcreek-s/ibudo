import Darwin
import Foundation
import IbudoCore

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
    let string = String(data: data, encoding: .utf8) ?? ""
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
    if readOnly {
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
        environment = await environmentWithoutFilters(
          arguments: arguments, environment: environment, timeout: request.timeout)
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
    let processResult = await processExecutor.run(invocation, onStart: onStart)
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

  private func environmentWithoutFilters(
    arguments: [String], environment: [String: String], timeout: TimeInterval
  ) async -> [String: String] {
    let result = await processExecutor.run(GitProcessInvocation(
      executableURL: gitExecutableURL,
      arguments: arguments + [
        "config", "--null", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|smudge|process|required)$",
      ],
      environment: environment, standardInput: .closed, timeout: timeout,
      allowsChildProcesses: false, stdoutLimit: 65_536, stderrLimit: 4_096))
    guard result.exitCode == 0, !result.stdoutTruncated, !result.timedOut, !result.cancelled
    else { return environment }
    let drivers = Set(result.stdout.split(separator: 0).compactMap { key -> String? in
      guard let name = String(data: key, encoding: .utf8), name.hasPrefix("filter."),
            let separator = name.lastIndex(of: ".")
      else { return nil }
      return String(name[..<separator])
    })
    let overrides = [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")]
    let configuredCount = environment["GIT_CONFIG_COUNT"] ?? ""
    guard !drivers.isEmpty,
          let count = Int(configuredCount.isEmpty ? "0" : configuredCount),
          count >= 0, count <= Int.max - drivers.count * overrides.count
    else { return environment }

    // Key/value pairs also accept driver names containing "=".
    var environment = environment
    var index = count
    for driver in drivers.sorted() {
      for (setting, value) in overrides {
        environment["GIT_CONFIG_KEY_\(index)"] = "\(driver).\(setting)"
        environment["GIT_CONFIG_VALUE_\(index)"] = value
        index += 1
      }
    }
    environment["GIT_CONFIG_COUNT"] = String(index)
    return environment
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
  public init() {}

  public func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    await run(invocation, onStart: {})
  }

  public func run(
    _ invocation: GitProcessInvocation, onStart: @escaping @Sendable () -> Void
  ) async -> GitProcessExecutionResult {
    let processBox = GitProcessBox()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // Process polling and pipe drains must not occupy Swift's cooperative workers.
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(
            returning: Self.runProcess(invocation, processBox: processBox, onStart: onStart))
        }
      }
    } onCancel: {
      processBox.terminate()
    }
  }

  private static let toolchainGitURL: URL? = {
    // /usr/bin/git may fork xcodebuild to locate Git. Resolve the active toolchain first.
    let selection = runProcess(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/xcode-select"),
        executableDisplayName: "xcode-select", arguments: ["-p"],
        environment: ProcessInfo.processInfo.environment, currentDirectoryURL: URL(fileURLWithPath: "/"),
        standardInput: .closed, timeout: 3, stdoutLimit: 4_096, stderrLimit: 1_024),
      processBox: GitProcessBox(), onStart: {})
    guard selection.exitCode == 0, !selection.stdoutTruncated,
      let directory = String(data: selection.stdout, encoding: .utf8)?
        .trimmingCharacters(in: .newlines), directory.hasPrefix("/")
    else { return nil }
    let git = URL(fileURLWithPath: directory).appendingPathComponent("usr/bin/git")
    return FileManager.default.isExecutableFile(atPath: git.path) ? git : nil
  }()

  /// Asks xcrun which Git /usr/bin/git would run for this request's DEVELOPER_DIR.
  /// Returns nil when xcrun rejects it, so the read fails the way a mutation would.
  static func launcherGitURL(for invocation: GitProcessInvocation) -> URL? {
    guard invocation.environment["DEVELOPER_DIR"] != nil else { return toolchainGitURL }
    let lookup = runProcess(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/xcrun"),
        executableDisplayName: "xcrun", arguments: ["--find", "git"],
        environment: invocation.environment, currentDirectoryURL: invocation.currentDirectoryURL,
        standardInput: .closed, timeout: 3, stdoutLimit: 4_096, stderrLimit: 1_024),
      processBox: GitProcessBox(), onStart: {})
    guard lookup.exitCode == 0, !lookup.stdoutTruncated,
      let path = String(data: lookup.stdout, encoding: .utf8)?.trimmingCharacters(in: .newlines),
      path.hasPrefix("/")
    else { return nil }
    return URL(fileURLWithPath: path)
  }

  private static func runProcess(
    _ invocation: GitProcessInvocation,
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
      let executable = invocation.executableURL.path == "/usr/bin/git"
        ? (Self.launcherGitURL(for: invocation) ?? invocation.executableURL)
        : invocation.executableURL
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

private final class GitInputWriter: @unchecked Sendable {
  private let data: Data
  private let handle: FileHandle
  private let group = DispatchGroup()
  private let queue = DispatchQueue(label: "ibudo.git.input-writer")

  init(data: Data, handle: FileHandle) {
    self.data = data
    self.handle = handle
    _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  func start() {
    group.enter()
    queue.async {
      try? self.handle.write(contentsOf: self.data)
      try? self.handle.close()
      self.group.leave()
    }
  }

  func finish() {
    _ = group.wait(timeout: .now() + 1)
  }
}

private final class GitProcessBox: @unchecked Sendable {
  private let lock = NSLock()
  private let wakeSemaphore = DispatchSemaphore(value: 0)
  private let exitSemaphore = DispatchSemaphore(value: 0)
  private var process: Process?
  private var wasCancelled = false
  private var didExit = false

  var cancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return wasCancelled
  }

  var exited: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didExit
  }

  func markExited() {
    lock.lock()
    didExit = true
    lock.unlock()
    exitSemaphore.signal()
    wakeSemaphore.signal()
  }

  func set(_ process: Process) {
    lock.lock()
    let shouldTerminate = wasCancelled
    self.process = process
    lock.unlock()
    if shouldTerminate {
      process.terminate()
      wakeSemaphore.signal()
    }
  }

  func terminate() {
    lock.lock()
    wasCancelled = true
    let process = process
    lock.unlock()
    process?.terminate()
    wakeSemaphore.signal()
  }

  func waitForWake(until deadline: Date) {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return }
    _ = wakeSemaphore.wait(timeout: .now() + remaining)
  }

  func waitForExit(until deadline: Date) {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return }
    _ = exitSemaphore.wait(timeout: .now() + remaining)
  }
}

private final class GitBoundedOutputCollector: @unchecked Sendable {
  private let limit: Int
  private let lock = NSLock()
  private var data = Data()
  private var isTruncated = false

  init(limit: Int) {
    self.limit = max(0, limit)
  }

  func append(_ chunk: Data) {
    guard chunk.isEmpty == false else {
      return
    }

    lock.lock()
    defer { lock.unlock() }

    let remaining = limit - data.count
    if remaining > 0 {
      data.append(chunk.prefix(remaining))
    }
    if chunk.count > max(remaining, 0) {
      isTruncated = true
    }
  }

  func snapshot() -> (data: Data, truncated: Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (data, isTruncated)
  }
}

private final class GitOutputDrains: @unchecked Sendable {
  private let stdout: FileHandle
  private let stderr: FileHandle
  private let stdoutCollector: GitBoundedOutputCollector
  private let stderrCollector: GitBoundedOutputCollector
  private let group = DispatchGroup()
  private let queue = DispatchQueue(label: "ibudo.git.output-drain", attributes: .concurrent)

  init(
    stdout: FileHandle,
    stderr: FileHandle,
    stdoutCollector: GitBoundedOutputCollector,
    stderrCollector: GitBoundedOutputCollector
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.stdoutCollector = stdoutCollector
    self.stderrCollector = stderrCollector
  }

  func start() {
    drain(stdout, into: stdoutCollector)
    drain(stderr, into: stderrCollector)
  }

  func finish() -> (stdout: (data: Data, truncated: Bool), stderr: (data: Data, truncated: Bool)) {
    _ = group.wait(timeout: .now() + 1)
    return (stdoutCollector.snapshot(), stderrCollector.snapshot())
  }

  private func drain(_ handle: FileHandle, into collector: GitBoundedOutputCollector) {
    group.enter()
    queue.async {
      while true {
        let chunk = handle.readData(ofLength: 8_192)
        if chunk.isEmpty {
          break
        }
        collector.append(chunk)
      }
      self.group.leave()
    }
  }
}

extension StringProtocol {
  fileprivate func prefixString(_ maxLength: Int) -> String {
    String(prefix(maxLength))
  }
}
