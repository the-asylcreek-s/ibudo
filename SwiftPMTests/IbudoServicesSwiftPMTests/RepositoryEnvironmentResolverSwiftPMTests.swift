import Darwin
import Foundation
@testable import IbudoServices
import Testing

@Suite("RepositoryEnvironment", .serialized)
struct RepositoryEnvironmentResolverSwiftPMTests {
  private func home() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func resolver(
    home: URL, shell: String = "/bin/zsh", session: [String: String] = [:],
    timeout: Duration = .seconds(5)
  ) -> RepositoryEnvironmentResolver {
    RepositoryEnvironmentResolver(
      account: { .init(name: "synthetic-user", home: home.path, shell: shell) },
      session: { session }, timeout: timeout)
  }

  @Test func baselineUsesAccountAndAllowlistedSessionOnly() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    setenv("IBUDO_REPOSITORY_ENV_TEST_PARENT", "synthetic-parent-value", 1)
    defer { unsetenv("IBUDO_REPOSITORY_ENV_TEST_PARENT") }
    let config = directory.appendingPathComponent("configuration").path
    let environment = try await resolver(home: directory, session: [
      "ZDOTDIR": directory.path, "GH_CONFIG_DIR": config, "GH_TOKEN": "synthetic-token",
      "HOME": "/wrong-home", "IBUDO_TRANSIENT": "synthetic-parent-value",
    ]).resolve(root: directory.path)
    #expect(environment["HOME"] == directory.path)
    #expect(environment["USER"] == "synthetic-user")
    #expect(environment["GH_CONFIG_DIR"] == config)
    #expect(environment["GH_TOKEN"] == "synthetic-token")
    #expect(environment["IBUDO_TRANSIENT"] == nil)
    #expect(environment["IBUDO_REPOSITORY_ENV_TEST_PARENT"] == nil)
  }

  @Test func zshHooksCaptureExportsRemovalsNoiseAndSeparateRoots() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    try """
      print startup-noise
      print stderr-noise >&2
      export PATH=/synthetic/bin:/usr/bin:/bin
      export GH_CONFIG_DIR="$HOME/gh-config"
      function chpwd() { export DIRECTORY_HOOK="$PWD"; unset GH_TOKEN; }
      function update_environment() { export PROMPT_HOOK="$PWD"; export MULTILINE=$'one\\ntwo=three'; }
      precmd_functions=(update_environment)
      """.write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    let first = directory.appendingPathComponent("first ' root")
    let second = directory.appendingPathComponent("second")
    for root in [first, second] {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    let service = resolver(home: directory, session: ["ZDOTDIR": directory.path, "GH_TOKEN": "synthetic"])
    for root in [first, second] {
      let environment = try await service.resolve(root: root.path)
      #expect(environment["PATH"] == "/synthetic/bin:/usr/bin:/bin")
      #expect(environment["GH_CONFIG_DIR"] == directory.path + "/gh-config")
      #expect(environment["DIRECTORY_HOOK"] == root.path)
      #expect(environment["PROMPT_HOOK"] == root.path)
      #expect(environment["MULTILINE"] == "one\ntwo=three")
      #expect(environment["GH_TOKEN"] == nil)
    }
  }

  @Test func bashLoginAndPromptCommand() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    try """
      echo startup-noise
      export GH_CONFIG_DIR="$HOME/bash-config"
      PROMPT_COMMAND='export PROMPT_ROOT="$PWD"; unset GH_TOKEN'
      """.write(to: directory.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
    let environment = try await resolver(home: directory, shell: "/bin/bash", session: ["GH_TOKEN": "synthetic"])
      .resolve(root: directory.path)
    #expect(environment["PROMPT_ROOT"] == directory.path)
    #expect(environment["GH_CONFIG_DIR"] == directory.path + "/bash-config")
    #expect(environment["GH_TOKEN"] == nil)
  }

  @Test func failuresAreTypedAndRedacted() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    await #expect(throws: RepositoryEnvironmentError.invalidRoot) {
      try await resolver(home: directory).resolve(root: "relative")
    }
    await #expect(throws: RepositoryEnvironmentError.unsupportedShell) {
      try await resolver(home: directory, shell: "/bin/sh").resolve(root: directory.path)
    }
    await #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try await resolver(home: directory).resolve(root: directory.path + "/missing")
    }
    try "exit 0".write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    await #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try await resolver(home: directory, session: ["ZDOTDIR": directory.path]).resolve(root: directory.path)
    }
    #expect(String(describing: RepositoryEnvironmentError.captureFailed) == "captureFailed")
  }

  @Test func captureDecoderRejectsPartialTransport() throws {
    #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try RepositoryEnvironmentResolver.decode(Data("A=value".utf8))
    }
    #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try RepositoryEnvironmentResolver.decode(Data("broken\0".utf8))
    }
    #expect(try RepositoryEnvironmentResolver.decode(Data("A=\0B=x=y\0".utf8)) == ["A": "", "B": "x=y"])
  }

  @Test func timeoutKillsHookChildren() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    try """
      /bin/sleep 60 &
      print $! > "$HOME/child-pid"
      wait
      """.write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    await #expect(throws: RepositoryEnvironmentError.timedOut) {
      try await resolver(home: directory, session: ["ZDOTDIR": directory.path], timeout: .seconds(2))
        .resolve(root: directory.path)
    }
    let pidText = try String(contentsOf: directory.appendingPathComponent("child-pid"), encoding: .utf8)
    let pid = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
    for _ in 0..<50 {
      if kill(pid, 0) == -1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(kill(pid, 0) == -1)
  }

  @Test(arguments: ["success", "timeout", "cancel", "startup-exit"])
  func jobControlChildrenAreStopped(outcome: String) async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hook = outcome == "success" ? "" : (outcome == "startup-exit" ? "exit 1" : "wait")
    try """
      set -m
      /bin/sleep 60 &
      echo $! > "$HOME/child-pid"
      \(hook)
      """.write(to: directory.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
    let service = resolver(home: directory, shell: "/bin/bash", timeout: .seconds(2))
    let task = Task { try await service.resolve(root: directory.path) }
    if outcome == "cancel" {
      for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("child-pid").path) { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      task.cancel()
      await #expect(throws: RepositoryEnvironmentError.cancelled) { try await task.value }
    } else if outcome == "startup-exit" {
      await #expect(throws: RepositoryEnvironmentError.captureFailed) { try await task.value }
    } else if outcome == "timeout" {
      await #expect(throws: RepositoryEnvironmentError.timedOut) { try await task.value }
    } else {
      let environment = try await task.value
      #expect(environment["HOME"] == directory.path)
    }
    let pidText = try String(contentsOf: directory.appendingPathComponent("child-pid"), encoding: .utf8)
    let pid = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
    defer { kill(pid, SIGKILL) }
    for _ in 0..<50 {
      if kill(pid, 0) == -1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(kill(pid, 0) == -1)
  }

  @Test func captureTransportEnforcesByteLimit() throws {
    let process = RepositoryEnvironmentProcess(
      deadline: .now.advanced(by: .seconds(2)), cancellation: RepositoryEnvironmentCancellation())
    #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try process.run(
        executable: "/usr/bin/printf", arguments: ["%0100d", "0"],
        environment: [:], directory: "/", limit: 32)
    }
  }

  @Test func boundedCaptureRejectsOversizedEnvironment() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    try "export OVERSIZED=${(l:2200000::x:)}".write(
      to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    await #expect(throws: RepositoryEnvironmentError.captureFailed) {
      try await resolver(home: directory, session: ["ZDOTDIR": directory.path]).resolve(root: directory.path)
    }
  }

  @Test func cancellationStopsCapture() async throws {
    let directory = try home()
    defer { try? FileManager.default.removeItem(at: directory) }
    try "/bin/sleep 60".write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    let service = resolver(home: directory, session: ["ZDOTDIR": directory.path])
    let task = Task { try await service.resolve(root: directory.path) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    await #expect(throws: RepositoryEnvironmentError.cancelled) { try await task.value }
  }
}
