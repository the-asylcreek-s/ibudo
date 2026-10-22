import Darwin
import Foundation

/// A private process session and bounded pipe keep shell startup and hooks cancellable.
final class RepositoryEnvironmentCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  func cancel() { lock.withLock { cancelled = true } }
  var isCancelled: Bool { lock.withLock { cancelled } }
}

struct RepositoryEnvironmentProcess {
  let deadline: ContinuousClock.Instant
  let cancellation: RepositoryEnvironmentCancellation

  func check() throws {
    if cancellation.isCancelled { throw RepositoryEnvironmentError.cancelled }
    if ContinuousClock.now >= deadline { throw RepositoryEnvironmentError.timedOut }
  }

  func run(
    executable: String, arguments: [String], environment: [String: String],
    directory: String, captureDescriptor: Int32 = STDOUT_FILENO,
    limit: Int = 2 * 1024 * 1024
  ) throws -> (status: Int32, data: Data) {
    try check()
    var descriptors: [Int32] = [0, 0]
    guard pipe(&descriptors) == 0 else { throw RepositoryEnvironmentError.captureFailed }
    let readFD = descriptors[0]
    let writeFD = descriptors[1]
    defer { close(readFD); close(writeFD) }
    _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
    _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
    guard fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else {
      throw RepositoryEnvironmentError.captureFailed
    }
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else {
      throw RepositoryEnvironmentError.captureFailed
    }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attributes) == 0 else {
      throw RepositoryEnvironmentError.captureFailed
    }
    defer { posix_spawnattr_destroy(&attributes) }
    guard
      posix_spawn_file_actions_addchdir_np(&actions, directory) == 0,
      posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
      posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
      posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
      posix_spawn_file_actions_adddup2(&actions, writeFD, captureDescriptor) == 0,
      posix_spawn_file_actions_addclose(&actions, readFD) == 0,
      posix_spawn_file_actions_addclose(&actions, writeFD) == 0,
      posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0
    else { throw RepositoryEnvironmentError.captureFailed }

    let argv = ([executable] + arguments).map { strdup($0) } + [nil]
    let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    let result = argv.withUnsafeBufferPointer { args in
      envp.withUnsafeBufferPointer { env in
        posix_spawn(&pid, executable, &actions, &attributes, args.baseAddress!, env.baseAddress!)
      }
    }
    guard result == 0 else { throw RepositoryEnvironmentError.captureFailed }
    var reaped = false
    defer {
      Self.stopAndKillSession(pid)
      if !reaped {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
      }
    }
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while true {
      try check()
      // Bound each drain so a continuously writing child cannot starve the deadline.
      for _ in 0..<32 {
        let count = read(readFD, &buffer, buffer.count)
        if count > 0 {
          guard output.count + count <= limit else { throw RepositoryEnvironmentError.captureFailed }
          output.append(contentsOf: buffer.prefix(count))
        } else if count == -1 && errno != EAGAIN && errno != EINTR {
          throw RepositoryEnvironmentError.captureFailed
        } else { break }
      }
      var status: Int32 = 0
      let waited = waitpid(pid, &status, WNOHANG)
      if waited == pid {
        reaped = true
        // Read bytes queued just before exit, without waiting for inherited descriptors.
        while true {
          let count = read(readFD, &buffer, buffer.count)
          if count <= 0 { break }
          guard output.count + count <= limit else { throw RepositoryEnvironmentError.captureFailed }
          output.append(contentsOf: buffer.prefix(count))
          try check()
        }
        return (status, output)
      }
      if waited == -1 && errno != EINTR { throw RepositoryEnvironmentError.captureFailed }
      usleep(10_000)
    }
  }

  private static func stopAndKillSession(_ session: pid_t) {
    // Job-control children retain the session even if startup exits and reparents them.
    // Stop members before rescanning so they cannot keep creating new descendants.
    var members = Set<pid_t>()
    while true {
      let capacity = max(1024, Int(proc_listallpids(nil, 0)) + 128)
      var processes = [pid_t](repeating: 0, count: capacity)
      let count = proc_listallpids(&processes, Int32(capacity * MemoryLayout<pid_t>.size))
      var discovered = false
      for pid in processes.prefix(max(0, min(Int(count), capacity))) where pid > 0 {
        if getsid(pid) == session, members.insert(pid).inserted {
          kill(pid, SIGSTOP)
          discovered = true
        }
      }
      if !discovered { break }
    }
    for pid in members where getsid(pid) == session { kill(pid, SIGKILL) }
    // Always terminate the leader group even if process enumeration failed.
    kill(-session, SIGKILL)
  }
}
