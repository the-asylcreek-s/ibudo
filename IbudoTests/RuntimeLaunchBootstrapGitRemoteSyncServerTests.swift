import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

/// The app's own local server owns Git in production, so these tests compose the runtime with no
/// Git test seams and put a transport in front of real `git` where the server would be.
@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncServerTests: XCTestCase {
  func testPaletteFetchWithoutSidebarReconcilesLocalTruth() async throws {
    let fixture = try ServerRemoteSyncRepository()
    defer { fixture.remove() }
    try fixture.advanceRemote()
    let runtime = try makeServerBackedRuntime(repository: fixture.local)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let coordinator = try XCTUnwrap(runtime.gitRuntimeCoordinator.remoteSyncWorkflowCoordinator)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.fetch"), context: runtime.currentActionContext())
    await coordinator.waitForIdle()

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.fetch")))
    let projection = try XCTUnwrap(coordinator.projection(for: context.repositoryID))
    XCTAssertEqual(projection.lastInlineOutcome, .succeeded)
    XCTAssertEqual(projection.lastInlineDiagnosticCode, "git_remote_fetch_succeeded")
    let remoteHead = try fixture.git(["rev-parse", "origin/main"], in: fixture.local)
    let otherHead = try fixture.git(["rev-parse", "HEAD"], in: fixture.other)
    XCTAssertEqual(remoteHead, otherHead, "the fetch should have moved origin/main")
  }

  private func makeServerBackedRuntime(repository: URL) throws -> IbudoRuntime {
    let server = LocalServerService(
      socketPath: "/unused-remote-sync-fixture.sock",
      client: ServerServiceClient(transport: ProcessGitServerTransport()))
    return try RuntimeLaunchBootstrap.runtime(
      localServer: server, localBinding: ManagedSSHServerBootstrap(localServer: server),
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }, defaultTerminalCWD: repository.path)
  }
}

private let realGit: String = {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
  process.arguments = ["--find", "git"]
  let output = Pipe()
  process.standardOutput = output
  try? process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}()

private func runRealGit(_ arguments: [String], in directory: URL, environment: [String: String] = [:])
  throws -> (status: Int32, stdout: Data, stderr: Data)
{
  let process = Process()
  process.executableURL = URL(fileURLWithPath: realGit)
  process.arguments = arguments
  process.currentDirectoryURL = directory
  process.environment = [
    "PATH": "/usr/bin:/bin", "HOME": directory.path, "GIT_TERMINAL_PROMPT": "0",
    "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
  ].merging(environment) { $1 }
  let out = Pipe()
  let err = Pipe()
  process.standardOutput = out
  process.standardError = err
  try process.run()
  let stdout = out.fileHandleForReading.readDataToEndOfFile()
  let stderr = err.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return (process.terminationStatus, stdout, stderr)
}

/// `main` is published to a bare `origin` and tracked, so a fetch has something to move.
private struct ServerRemoteSyncRepository {
  let root: URL
  let local: URL
  let other: URL
  private let remote: URL

  init() throws {
    root = try runtimeTemporaryDirectory().resolvingSymlinksInPath()
    local = root.appendingPathComponent("local", isDirectory: true)
    other = root.appendingPathComponent("other", isDirectory: true)
    remote = root.appendingPathComponent("remote.git", isDirectory: true)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    try git(["init", "--bare", "-b", "main", remote.path], in: root)
    try git(["init", "-b", "main"], in: local)
    try configureIdentity(in: local)
    try Data("fixture\n".utf8).write(to: local.appendingPathComponent("fixture.txt"))
    try git(["add", "fixture.txt"], in: local)
    try git(["commit", "-m", "fixture"], in: local)
    try git(["remote", "add", "origin", remote.path], in: local)
    try git(["push", "-u", "origin", "main"], in: local)
  }

  /// A commit on `origin/main` that `local` has not fetched.
  func advanceRemote() throws {
    try git(["clone", remote.path, other.path], in: root)
    try configureIdentity(in: other)
    try Data("remote\n".utf8).write(to: other.appendingPathComponent("remote.txt"))
    try git(["add", "remote.txt"], in: other)
    try git(["commit", "-m", "remote"], in: other)
    try git(["push", "origin", "main"], in: other)
  }

  func remove() { try? FileManager.default.removeItem(at: root) }

  @discardableResult
  func git(_ arguments: [String], in directory: URL) throws -> String {
    let result = try runRealGit(arguments, in: directory)
    guard result.status == 0 else {
      throw NSError(
        domain: "ServerRemoteSyncRepository", code: Int(result.status),
        userInfo: [
          NSLocalizedDescriptionKey: String(decoding: result.stderr, as: UTF8.self)
        ])
    }
    return String(decoding: result.stdout, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func configureIdentity(in directory: URL) throws {
    try git(["config", "user.email", "ibudo@example.invalid"], in: directory)
    try git(["config", "user.name", "Ibudo Tests"], in: directory)
  }
}

/// Speaks the server's Git command protocol and runs each command with the real `git` binary.
private actor ProcessGitServerTransport: ServerServiceTransport {
  private struct Output {
    var stdout = Data()
    var stderr = Data()
  }
  private var outputs: [String: Output] = [:]

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
    let envelope = outer["service"] as! [String: Any]
    let payload = envelope["payload"] as? [String: Any] ?? [:]
    let result: [String: Any]
    switch envelope["method"] as? String {
    case "server.info":
      result = [
        "hostname": "server", "home": "/server", "os": "darwin",
        "methods": ["git.command.start", "git.lease.acquire"],
      ]
    case "git.lease.acquire", "git.lease.renew": result = ["lease": "lease"]
    case "git.lease.release", "git.command.ack", "git.command.input": result = [:]
    case "git.command.start": result = try start(payload)
    case "git.command.page": result = page(payload)
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": envelope["id"]!, "revision": 0, "result": result,
        "identity": ["serverID": "installation", "epoch": "process"],
      ],
    ])
  }

  private func start(_ payload: [String: Any]) throws -> [String: Any] {
    let command = payload["request"] as! [String: Any]
    let id = payload["id"] as! String
    var value: [String: Any] = [
      "timedOut": false, "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false,
    ]
    var output = Output()
    if command["method"] as? String == "git.discover" {
      let path = URL(fileURLWithPath: command["cwd"] as! String)
      let top = try runRealGit(["rev-parse", "--show-toplevel"], in: path)
      let root = String(decoding: top.stdout, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      value["repositories"] = [["root": root, "token": "repository"]]
      value["exitCode"] = top.status
      value["didStart"] = true
    } else {
      let directory = URL(fileURLWithPath: (command["root"] ?? command["cwd"]) as! String)
      let run = try runRealGit(
        command["arguments"] as? [String] ?? [], in: directory,
        environment: command["environment"] as? [String: String] ?? [:])
      output = Output(stdout: run.stdout, stderr: run.stderr)
      value["exitCode"] = run.status
      value["didStart"] = true
    }
    outputs[id] = output
    return [
      "state": "completed", "didStart": true, "result": value,
      "stdoutBytes": output.stdout.count, "stderrBytes": output.stderr.count, "dataBytes": 0,
    ]
  }

  private func page(_ payload: [String: Any]) -> [String: Any] {
    let output = outputs[payload["id"] as! String] ?? Output()
    let stream = payload["stream"] as? String == "stderr" ? output.stderr : output.stdout
    return ["data": stream.base64EncodedString()]
  }
}
