import Darwin
import Foundation
import IbudoCore

struct SSHSessionLaunchError: Error, Equatable {
  let code: SSHProcessLaunchFailureCode
}

final class SSHOwnedConnection: @unchecked Sendable, Equatable {
  let directoryURL: URL
  let socketPath: String
  private let imagePasteEligibility = SSHCapabilityGenerationEligibility()
  private let base: SSHInvocation
  private let lock = NSLock()
  private var ended = false

  init(base: SSHInvocation, parentDirectory: URL = URL(filePath: "/tmp")) throws {
    self.base = base
    var template = Array(parentDirectory.appending(path: "ibudo-ssh-XXXXXXXX").path.utf8CString)
    guard let path = mkdtemp(&template) else {
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }
    directoryURL = URL(filePath: String(cString: path))
    socketPath = directoryURL.appending(path: "s").path
    guard socketPath.utf8.count <= 86 else {
      try? FileManager.default.removeItem(at: directoryURL)
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }
  }

  var isClosed: Bool { lock.withLock { ended } }

  static func == (lhs: SSHOwnedConnection, rhs: SSHOwnedConnection) -> Bool { lhs === rhs }

  deinit { close() }

  func close() {
    imagePasteEligibility.end()
    let shouldClose = lock.withLock {
      guard !ended else { return false }
      ended = true
      return true
    }
    if shouldClose {
      let process = Process()
      process.executableURL = URL(filePath: base.executable)
      process.arguments = [
        "-F", "/dev/null", "-S", socketPath, "-O", "exit", "ibudo-owned-connection",
      ]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      let directory = directoryURL
      process.terminationHandler = { _ in try? FileManager.default.removeItem(at: directory) }
      do {
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
          if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
      } catch { try? FileManager.default.removeItem(at: directory) }
    }
  }

  func imagePasteDestination(
    paneContentID: PaneContentID, environment: [String: String], command: String
  ) -> SSHCapabilityPreparedDestination {
    SSHCapabilityPreparedDestination(
      executablePath: base.executable,
      arguments: slaveArguments(["-T", "-o", "BatchMode=yes"] + base.arguments) + [command],
      environment: SSHCapabilityEnvironmentPolicy.profile(
        captured: environment, agentAuthentication: .disabled),
      identity: SSHCapabilityProcessIdentity(
        paneContentID: paneContentID, generation: SSHCapabilityConnectionGeneration(), role: .upload
      ),
      deadline: .seconds(30), stdoutLimit: 256, stderrLimit: 1024,
      authorization: SSHCapabilitySpawnAuthorization(eligibility: imagePasteEligibility))
  }

  func slaveArguments(_ arguments: [String]) -> [String] {
    ["-F", "/dev/null"] + privateConnectionArguments + reusableArguments(arguments)
  }

  func sessionArguments(_ arguments: [String]) -> [String] {
    ["-o", "ClearAllForwardings=yes"] + privateConnectionArguments + reusableArguments(arguments)
  }

  private var privateConnectionArguments: [String] {
    [
      "-o", "ControlPath=\(socketPath)", "-o", "ControlMaster=no", "-o", "ControlPersist=no",
      "-o", "ProxyCommand=/usr/bin/false", "-o", "ProxyJump=none", "-o", "PermitLocalCommand=no",
    ]
  }

  private func reusableArguments(_ arguments: [String]) -> [String] {
    var reusableArguments: [String] = []
    var index = 0
    while index < arguments.count {
      switch arguments[index] {
      case "-i" where index + 1 < arguments.count:
        index += 2
      case "-F" where index + 1 < arguments.count:
        index += 2
      case let option where ["-o", "-l", "-p"].contains(option) && index + 1 < arguments.count:
        reusableArguments.append(contentsOf: arguments[index...index + 1])
        index += 2
      case "-tt", "-T":
        reusableArguments.append(arguments[index])
        index += 1
      default:
        reusableArguments.append(contentsOf: arguments[index...])
        index = arguments.count
      }
    }
    return reusableArguments
  }

  var checkInvocation: SSHInvocation {
    SSHInvocation(
      executable: base.executable,
      arguments: ["-F", "/dev/null", "-S", socketPath, "-O", "check", "ibudo-owned-connection"])
  }

  func invocation(session: SSHInvocation) -> SSHInvocation {
    let owner = SSHInvocation(
      executable: base.executable,
      arguments: ["-M", "-N", "-S", socketPath, "-o", "ControlPersist=no"] + base.arguments)
    let slave = SSHInvocation(
      executable: session.executable, arguments: sessionArguments(session.arguments))
    let script = """
      owner= session= check=
      cleanup() {
        trap - EXIT HUP INT TERM
        [ -z "$check" ] || kill -KILL "$check" 2>/dev/null
        [ -z "$session" ] || kill "$session" 2>/dev/null
        [ -z "$owner" ] || kill "$owner" 2>/dev/null
        [ -z "$check" ] || wait "$check" 2>/dev/null
        [ -z "$session" ] || wait "$session" 2>/dev/null
        [ -z "$owner" ] || wait "$owner" 2>/dev/null
        /bin/rm -rf \(Self.quote(directoryURL.path))
      }
      trap cleanup EXIT
      trap 'exit 130' HUP INT TERM
      [ -d \(Self.quote(directoryURL.path)) ] || exit 130
      \(Self.command(owner)) </dev/tty &
      owner=$!
      while :; do
        [ -d \(Self.quote(directoryURL.path)) ] || exit 130
        if ! kill -0 "$owner" 2>/dev/null; then
          wait "$owner"
          result=$?
          owner=
          exit "$result"
        fi
        if [ -S \(Self.quote(socketPath)) ]; then
          \(Self.command(checkInvocation)) >/dev/null 2>&1 &
          check=$!
          remaining=20
          while kill -0 "$check" 2>/dev/null; do
            if [ "$remaining" -eq 0 ]; then kill -KILL "$check" 2>/dev/null; break; fi
            /bin/sleep 0.05
            remaining=$((remaining - 1))
          done
          wait "$check" 2>/dev/null
          result=$?
          check=
          [ "$result" -ne 0 ] || break
        fi
        /bin/sleep 0.1
      done
      [ -d \(Self.quote(directoryURL.path)) ] || exit 130
      \(Self.command(slave)) </dev/tty &
      session=$!
      wait "$session"
      result=$?
      session=
      exit "$result"
      """
    return SSHInvocation(executable: "/bin/sh", arguments: ["-c", script])
  }

  func waitUntilAuthenticated(environment: [String: String]) async throws {
    while true {
      try Task.checkCancellation()
      guard !lock.withLock({ ended }) else { throw CancellationError() }
      if FileManager.default.fileExists(atPath: socketPath),
        try await check(environment: environment)
      {
        try Task.checkCancellation()
        guard !lock.withLock({ ended }) else { throw CancellationError() }
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func check(environment: [String: String]) async throws -> Bool {
    let process = Process()
    process.executableURL = URL(filePath: checkInvocation.executable)
    process.arguments = checkInvocation.arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    do {
      while process.isRunning && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
      return process.terminationStatus == 0
    } catch {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      throw error
    }
  }

  private static func command(_ invocation: SSHInvocation) -> String {
    ([invocation.executable] + invocation.arguments).map(quote).joined(separator: " ")
  }

  private static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }
}
