import Foundation
import IbudoCore
import IbudoServices

struct StashTemporaryGitRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-stash-mutation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    do {
      try git(["init"])
      try git(["checkout", "-b", "main"])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.com"])
      try write("tracked.txt", "initial\n")
      try git(["add", "tracked.txt"])
      try git(["commit", "-m", "Initial"])
    } catch {
      try? remove()
      throw error
    }
  }

  func write(_ path: String, _ body: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(body.utf8).write(to: url)
  }

  func read(_ path: String) throws -> String {
    String(data: try Data(contentsOf: root.appendingPathComponent(path)), encoding: .utf8) ?? ""
  }

  func git(_ arguments: [String]) throws {
    _ = try gitOutput(arguments)
  }

  func gitString(_ arguments: [String]) throws -> String {
    String(data: try gitOutput(arguments), encoding: .utf8) ?? ""
  }

  func statusPorcelain() throws -> String {
    try gitString(["status", "--porcelain"])
  }

  func stashCount() throws -> Int {
    try gitString(["stash", "list"]).split(separator: "\n").count
  }

  func stashEntry() throws -> GitStashEntry {
    let objectID = try GitObjectID(
      gitString(["rev-parse", "--verify", "stash@{0}^{commit}"])
        .trimmingCharacters(in: .whitespacesAndNewlines))
    return GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "")
  }

  func cachedNames() throws -> [String] {
    try gitString(["diff", "--cached", "--name-only"])
      .split(separator: "\n")
      .map(String.init)
      .sorted()
  }

  func fileExists(_ path: String) throws -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
  }

  func installIgnoredFixture() throws {
    try write(".gitignore", "ignored.txt\n")
    try git(["add", ".gitignore"])
    try git(["commit", "-m", "Ignore fixture"])
    try write("ignored.txt", "ignored\n")
  }

  func gitOutput(_ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0 else {
      throw StashTestFailure(
        description: String(
          data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    }
    return output
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

struct StashSynchronousGitCommandRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if case .data = request.standardInput { return await GitProcessCommandRunner().run(request) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", request.repoRoot] + request.arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    do {
      try process.run()
      process.waitUntilExit()
    } catch {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 127, commandSummary: "git unavailable")
    }
    let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
    let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
    return GitCommandResult(
      stdout: stdoutData,
      stderr: stderrData,
      exitCode: process.terminationStatus,
      commandSummary: GitDiagnosticText.commandSummary(
        repoRoot: request.repoRoot, arguments: request.arguments, secrets: []),
      stdoutPreview: String(data: stdoutData, encoding: .utf8) ?? "",
      stderrPreview: String(data: stderrData, encoding: .utf8) ?? ""
    )
  }
}

actor StashRecordingCommandRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  let result: GitCommandResult

  init(
    result: GitCommandResult = GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: 0, commandSummary: "git stash repo=repo")
  ) {
    self.result = result
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return result
  }
}

actor StashLiveAuthorization {
  private var current = true

  var isCurrent: Bool { current }

  func revoke() {
    current = false
  }
}

struct StashFixedPreflightObserver: GitStashPreflightObserving {
  let observation: GitStashPreflightObservation

  func observe(repoRoot: String, requestID: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    observation
  }
}

struct StashFixedObjectResolver: GitStashObjectResolving {
  let objectID: GitObjectID

  func resolve(repoRoot: String, selector: String, requestID: GitRequestID) async throws
    -> GitObjectID
  {
    objectID
  }
}

struct StashThrowingObjectResolver: GitStashObjectResolving {
  let error: GitCapturedDiffError

  func resolve(repoRoot: String, selector: String, requestID: GitRequestID) async throws
    -> GitObjectID
  {
    throw error
  }
}

actor StashSequencedCommandRunner: GitCommandRunning {
  private var results: [GitCommandResult]

  init(results: [GitCommandResult]) {
    self.results = results
  }

  func run(_ request: GitCommandRequest) -> GitCommandResult {
    results.removeFirst()
  }
}

enum ValidatedBoundaryMode: CustomStringConvertible {
  case updatePrelaunchFailure
  case updateStartedFailure
  case postUpdateApplyPrelaunchFailure
  case postUpdateApplyUncertain

  var description: String {
    switch self {
    case .updatePrelaunchFailure: "update-prelaunch"
    case .updateStartedFailure: "update-started"
    case .postUpdateApplyPrelaunchFailure: "apply-prelaunch"
    case .postUpdateApplyUncertain: "apply-uncertain"
    }
  }
}

actor StashValidatedBoundaryRunner: GitCommandRunning {
  private let mode: ValidatedBoundaryMode
  private var commitTreeCount = 0

  init(mode: ValidatedBoundaryMode) {
    self.mode = mode
  }

  func run(_ request: GitCommandRequest) -> GitCommandResult {
    let arguments = request.arguments
    if arguments.first == "diff" {
      return .succeeded(stdout: Data("bounded patch".utf8), stderr: Data())
    }
    if arguments.starts(with: ["stash", "create"]) {
      return successObject("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }
    if arguments.first == "rev-parse", arguments.contains("refs/stash") {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git rev-parse repo=repo")
    }
    if arguments.first == "rev-parse" {
      return GitCommandResult.succeeded(
        stdout: Data(
          """
          bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
          cccccccccccccccccccccccccccccccccccccccc
          dddddddddddddddddddddddddddddddddddddddd
          eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee

          """.utf8),
        stderr: Data()
      )
    }
    if arguments.first == "commit-tree" {
      commitTreeCount += 1
      return successObject(
        commitTreeCount == 1
          ? "ffffffffffffffffffffffffffffffffffffffff"
          : "1111111111111111111111111111111111111111")
    }
    if arguments.starts(with: ["apply", "--reverse", "--check"]) {
      return .succeeded(stdout: Data(), stderr: Data())
    }
    if arguments.first == "update-ref" {
      switch mode {
      case .updatePrelaunchFailure:
        return GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 127,
          commandSummary: "git update-ref repo=repo", didStart: false)
      case .updateStartedFailure:
        return GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 1,
          commandSummary: "git update-ref repo=repo")
      case .postUpdateApplyPrelaunchFailure, .postUpdateApplyUncertain:
        return .succeeded(stdout: Data(), stderr: Data())
      }
    }
    return GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: 127,
      commandSummary: "git apply repo=repo", didStart: false, outcomeUncertain: mode == .postUpdateApplyUncertain)
  }

  private func successObject(_ value: String) -> GitCommandResult {
    .succeeded(stdout: Data("\(value)\n".utf8), stderr: Data())
  }
}

actor StashSuspendedValidatedAuthorizationRunner: GitCommandRunning {
  private var commitTreeCount = 0
  private var plumbingFinished = false
  private var plumbingWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  private(set) var didRunUpdateRef = false
  private(set) var didRunReverseApply = false

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let arguments = request.arguments
    if arguments.first == "diff" {
      return .succeeded(stdout: Data("bounded patch".utf8), stderr: Data())
    }
    if arguments.starts(with: ["stash", "create"]) {
      return successObject("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }
    if arguments.first == "rev-parse", arguments.contains("refs/stash") {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 1, commandSummary: "git rev-parse repo=repo")
    }
    if arguments.first == "rev-parse" {
      return .succeeded(
        stdout: Data(
          """
          bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
          cccccccccccccccccccccccccccccccccccccccc
          dddddddddddddddddddddddddddddddddddddddd
          eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee

          """.utf8),
        stderr: Data()
      )
    }
    if arguments.first == "commit-tree" {
      commitTreeCount += 1
      return successObject(
        commitTreeCount == 1
          ? "ffffffffffffffffffffffffffffffffffffffff"
          : "1111111111111111111111111111111111111111")
    }
    if arguments.starts(with: ["apply", "--reverse", "--check"]) {
      plumbingFinished = true
      plumbingWaiters.forEach { $0.resume() }
      plumbingWaiters = []
      await withCheckedContinuation { releaseContinuation = $0 }
      return .succeeded(stdout: Data(), stderr: Data())
    }
    if arguments.first == "update-ref" {
      didRunUpdateRef = true
      return .succeeded(stdout: Data(), stderr: Data())
    }
    didRunReverseApply = true
    return .succeeded(stdout: Data(), stderr: Data())
  }

  func waitUntilPlumbingFinished() async {
    if plumbingFinished { return }
    await withCheckedContinuation { plumbingWaiters.append($0) }
  }

  func releasePlumbing() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }

  private func successObject(_ value: String) -> GitCommandResult {
    .succeeded(stdout: Data("\(value)\n".utf8), stderr: Data())
  }
}

actor StashSequencedPreflightObserver: GitStashPreflightObserving {
  private let observations: [GitStashPreflightObservation]
  private(set) var observationCount = 0

  init(observations: [GitStashPreflightObservation]) {
    self.observations = observations
  }

  func observe(repoRoot: String, requestID: GitRequestID) throws
    -> GitStashPreflightObservation
  {
    let index = min(observationCount, observations.count - 1)
    observationCount += 1
    return observations[index]
  }
}

actor StashAsyncGate {
  private var continuations: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func open() {
    isOpen = true
    let pending = continuations
    continuations.removeAll()
    pending.forEach { $0.resume() }
  }
}

actor StashReadiness {
  private var continuation: CheckedContinuation<Void, Never>?
  private var isReady = false

  func signal() {
    isReady = true
    continuation?.resume()
    continuation = nil
  }

  func wait() async {
    if isReady { return }
    await withCheckedContinuation { continuation = $0 }
  }
}

struct StashTestFailure: Error, CustomStringConvertible {
  let description: String
}
