import Darwin
import Foundation
import IbudoCore
import IbudoServices
import os

private let swiftPMTestTemplateRootPath: String = {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-swiftpm-templates-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  atexit {
    try? FileManager.default.removeItem(atPath: swiftPMTestTemplateRootPath)
  }
  return root.path
}()

enum SwiftPMTestGitBinary {
  static let url: URL = {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--find", "git"]
    process.standardOutput = output
    process.standardError = Pipe()
    if (try? process.run()) != nil {
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      if process.terminationStatus == 0,
        let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !path.isEmpty
      {
        return URL(fileURLWithPath: path)
      }
    }
    return URL(fileURLWithPath: "/usr/bin/git")
  }()

  private static let templateLock = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])

  static func cachedTemplate(key: String, build: (URL) throws -> Void) throws -> URL {
    if let existing = templateLock.withLock({ $0[key] }) { return existing }
    let root = URL(fileURLWithPath: swiftPMTestTemplateRootPath)
    let template = root.appendingPathComponent("\(key)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    do {
      try build(template)
    } catch {
      try? FileManager.default.removeItem(at: template)
      throw error
    }
    return templateLock.withLock { store in
      if let existing = store[key] {
        try? FileManager.default.removeItem(at: template)
        return existing
      }
      store[key] = template
      return template
    }
  }
}

extension GitBranchMutationResult {
  var succeeded: Bool {
    if case .commandStarted(.succeeded, _) = self { return true }
    return false
  }

  var diagnosticCode: String? {
    switch self {
    case .refused(let error), .commandStarted(.failed(let error), _), .possiblyDispatched(.failed(let error), _):
      error.diagnosticCode
    case .commandStarted(.succeeded, _), .possiblyDispatched(.succeeded, _):
      nil
    }
  }
}

struct BranchMutationRepository {
  let root: URL
  let service: GitRepositoryMutationService

  var repositoryID: GitRepositoryID {
    GitRepositoryID(root: root.resolvingSymlinksInPath().standardizedFileURL.path)
  }

  init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    operationQueue: GitOperationQueue = GitOperationQueue()
  ) throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-branch-mutation-\(UUID().uuidString)")
    service = GitRepositoryMutationService(
      commandRunner: commandRunner,
      operationQueue: operationQueue
    )
    let template = try SwiftPMTestGitBinary.cachedTemplate(key: "branch-mutation") { dir in
      func run(_ args: [String]) throws {
        let p = Process()
        p.executableURL = SwiftPMTestGitBinary.url
        p.arguments = ["-C", dir.path] + args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
          throw BranchMutationTestFailure(message: "git \(args.joined(separator: " ")) failed")
        }
      }
      try run(["init", "--initial-branch=main"])
      try run(["config", "user.name", "Ibudo Test"])
      try run(["config", "user.email", "ibudo@example.com"])
      try Data("main\n".utf8).write(to: dir.appendingPathComponent("tracked.txt"))
      try run(["add", "tracked.txt"])
      try run(["commit", "-m", "initial"])
    }
    try FileManager.default.copyItem(at: template, to: root)
  }

  func branch(_ name: String) throws {
    try git(["branch", name])
  }

  func switchTo(_ name: String) throws {
    try git(["switch", name])
  }

  func write(_ path: String, _ contents: String) throws {
    try Data(contents.utf8).write(to: root.appendingPathComponent(path))
  }

  func read(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: root.appendingPathComponent(path)), as: UTF8.self)
  }

  func commitAll(_ message: String) throws {
    try git(["add", "--all"])
    try git(["commit", "-m", message])
  }

  func currentBranch() throws -> String {
    try gitString(["branch", "--show-current"]).trimmingCharacters(in: .newlines)
  }

  func objectID(_ ref: String) throws -> String {
    try gitString(["rev-parse", "--verify", ref]).trimmingCharacters(in: .newlines)
  }

  func refExists(_ ref: String) throws -> Bool {
    gitResult(["show-ref", "--verify", "--quiet", ref]).status == 0
  }

  func upstream(_ branch: String) throws -> String {
    try gitString(["for-each-ref", "--format=%(upstream)", "refs/heads/\(branch)"])
      .trimmingCharacters(in: .newlines)
  }

  func commitOnDetachedFile(_ path: String, _ contents: String) throws -> String {
    try git(["checkout", "--detach", "main"])
    try write(path, contents)
    try commitAll(path)
    return try objectID("HEAD")
  }

  func configureRemote(_ name: String) throws {
    try git(["config", "remote.\(name).url", "https://example.com/\(name).git"])
    try git([
      "config", "remote.\(name).fetch",
      "+refs/heads/*:refs/remotes/\(name)/*",
    ])
  }

  func git(_ arguments: [String]) throws {
    let result = gitResult(arguments)
    guard result.status == 0 else {
      throw BranchMutationTestFailure(message: result.stderr)
    }
  }

  func gitString(_ arguments: [String]) throws -> String {
    let result = gitResult(arguments)
    guard result.status == 0 else {
      throw BranchMutationTestFailure(message: result.stderr)
    }
    return result.stdout
  }

  func gitResult(_ arguments: [String]) -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    do {
      try process.run()
      process.waitUntilExit()
    } catch {
      return (127, "", error.localizedDescription)
    }
    return (
      process.terminationStatus,
      String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}

struct BranchMutationTestFailure: Error {
  let message: String
}

actor BranchAuthorizationSequence {
  private var authorizationResults: [Bool]
  private(set) var callCount = 0

  init(_ authorizationResults: [Bool]) {
    self.authorizationResults = authorizationResults
  }

  func authorize() -> Bool {
    callCount += 1
    guard !authorizationResults.isEmpty else { return false }
    return authorizationResults.removeFirst()
  }
}

actor BranchRecordingCommandRunner: GitCommandRunning {
  private(set) var mutationArguments: [[String]] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if ["switch", "branch"].contains(request.arguments.first) {
      mutationArguments.append(request.arguments)
    }
    if request.arguments.starts(with: ["rev-parse", "--show-toplevel"]) {
      return success(request, stdout: Data("\(request.repoRoot)\n".utf8))
    }
    if request.arguments.starts(with: ["show-ref", "--verify", "--hash"]) {
      return failure(request, exitCode: 1)
    }
    if request.arguments.starts(with: ["check-ref-format", "--branch"]),
      let name = request.arguments.last
    {
      return success(request, stdout: Data("\(name)\n".utf8))
    }
    return success(request)
  }

  private func success(_ request: GitCommandRequest, stdout: Data = Data()) -> GitCommandResult {
    GitCommandResult(
      stdout: stdout,
      stderr: Data(),
      exitCode: 0,
      commandSummary: GitDiagnosticText.commandSummary(
        repoRoot: request.repoRoot,
        arguments: request.arguments,
        secrets: []
      )
    )
  }

  private func failure(_ request: GitCommandRequest, exitCode: Int32) -> GitCommandResult {
    GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: exitCode,
      commandSummary: GitDiagnosticText.commandSummary(
        repoRoot: request.repoRoot,
        arguments: request.arguments,
        secrets: []
      )
    )
  }
}

actor BranchMutationFailureRunner: GitCommandRunning {
  private let mutationResult: GitCommandResult
  private let targetFullRefName: String
  private(set) var mutationArguments: [[String]] = []

  var mutationCount: Int {
    mutationArguments.count
  }

  init(
    mutationResult: GitCommandResult,
    targetFullRefName: String = "refs/heads/feature"
  ) {
    self.mutationResult = mutationResult
    self.targetFullRefName = targetFullRefName
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "rev-parse":
      return success(request, stdout: Data("/repo\n".utf8))
    case "show-ref":
      return success(request, stdout: Data("\(String(repeating: "a", count: 40))\n".utf8))
    case "symbolic-ref":
      return success(request, stdout: Data("refs/heads/main\n".utf8))
    case "for-each-ref":
      let objectID = String(repeating: "a", count: 40)
      let record = "\(targetFullRefName)\0\(objectID)\0\0 \0\0\0\0\n"
      return success(request, stdout: Data(record.utf8))
    case "switch":
      mutationArguments.append(request.arguments)
      return mutationResult
    case "branch":
      mutationArguments.append(request.arguments)
      return mutationResult
    default:
      return success(request)
    }
  }

  private func success(_ request: GitCommandRequest, stdout: Data = Data()) -> GitCommandResult {
    GitCommandResult(
      stdout: stdout,
      stderr: Data(),
      exitCode: 0,
      commandSummary: GitDiagnosticText.commandSummary(
        repoRoot: request.repoRoot,
        arguments: request.arguments,
        secrets: []
      )
    )
  }
}

actor RepositoryDisappearingPreflightRunner: GitCommandRunning {
  private(set) var mutationArguments: [[String]] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.starts(with: ["rev-parse", "--show-toplevel"]) {
      return GitCommandResult.succeeded(
        stdout: Data("/repo\n".utf8),
        stderr: Data()
      )
    }
    if ["switch", "branch"].contains(request.arguments.first) {
      mutationArguments.append(request.arguments)
    }
    return GitCommandResult(
      stdout: Data(),
      stderr: Data("fatal: not a git repository".utf8),
      exitCode: 128,
      commandSummary: "git show-ref repo=repo",
      stderrPreview: "fatal: not a git repository"
    )
  }
}

actor RepositoryDisappearingAtNameValidationRunner: GitCommandRunning {
  private(set) var mutationArguments: [[String]] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.starts(with: ["rev-parse", "--show-toplevel"]) {
      return GitCommandResult.succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    }
    if ["switch", "branch"].contains(request.arguments.first) {
      mutationArguments.append(request.arguments)
    }
    return GitCommandResult(
      stdout: Data(),
      stderr: Data("fatal: not a git repository".utf8),
      exitCode: 128,
      commandSummary: "git check-ref-format repo=repo",
      stderrPreview: "fatal: not a git repository"
    )
  }
}

actor LocalizedRecordingGitRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private let processRunner = GitProcessCommandRunner()

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    var environment = request.environmentOverrides
    environment["LANG"] = "fr_FR.UTF-8"
    return await processRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot,
        arguments: request.arguments,
        environmentOverrides: environment,
        timeout: request.timeout,
        requestID: request.requestID,
        stdoutLimit: request.stdoutLimit,
        stderrLimit: request.stderrLimit
      ))
  }
}
