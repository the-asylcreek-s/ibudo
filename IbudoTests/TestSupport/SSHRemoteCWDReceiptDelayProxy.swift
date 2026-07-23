import Darwin
import Foundation
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

enum SSHRemoteCWDReceiptProxyCleanupBoundary: CaseIterable {
  case publicationRestore
  case listenerClose
  case clientClose
  case socketRemoval
  case directoryRemoval
}

final class SSHRemoteCWDReceiptDelayProxy: @unchecked Sendable {
  let socketURL: URL
  let socketDirectoryURL: URL
  let publicationURL: URL
  let originalPublication: Data

  private let upstreamSocketURL: URL
  private let receiptDelayMicroseconds: useconds_t
  private let queue = DispatchQueue(label: "ssh-remote-cwd-receipt-delay-proxy")
  private let connectionGroup = DispatchGroup()
  private let lock = NSLock()
  private let stopLock = NSLock()
  private let cleanupFault: @Sendable (SSHRemoteCWDReceiptProxyCleanupBoundary) throws -> Void
  private let replacementPublication: Data
  private var listener: Int32 = -1
  private var activeDescriptors: Set<Int32> = []
  private var admissions = 0
  private var publicationRestored = false
  private var listenerClosed = false
  private var connectionsClosed = false
  private var socketRemoved = false
  private var directoryRemoved = false
  private var cleanupComplete = false

  init(
    namespaceURL: URL,
    socketURL: URL,
    socketDirectoryURL: URL,
    receiptDelayMilliseconds: Int,
    cleanupFault: @escaping @Sendable (SSHRemoteCWDReceiptProxyCleanupBoundary) throws -> Void = {
      _ in
    }
  ) throws {
    self.socketURL = socketURL
    self.socketDirectoryURL = socketDirectoryURL
    self.cleanupFault = cleanupFault
    receiptDelayMicroseconds = useconds_t(receiptDelayMilliseconds * 1_000)
    let publications = try FileManager.default.contentsOfDirectory(
      at: namespaceURL,
      includingPropertiesForKeys: nil
    ).filter {
      $0.lastPathComponent.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil
    }
    guard publications.count == 1 else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("remote cwd publication unavailable")
    }
    publicationURL = publications[0]
    originalPublication = try Data(contentsOf: publicationURL)
    let fields = String(decoding: originalPublication, as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: false)
    guard fields.count == 4, fields[0] == "v1", fields[3].isEmpty else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("invalid remote cwd publication")
    }
    upstreamSocketURL = URL(filePath: String(fields[1]))
    listener = try Self.listen(at: socketURL)
    replacementPublication = Data("v1\n\(socketURL.path)\n\(fields[2])\n".utf8)
    try Self.atomicWrite(replacementPublication, to: publicationURL, mode: 0o600)
    queue.async { [self] in acceptConnections() }
  }

  var admittedConnectionCount: Int {
    lock.withLock { admissions }
  }

  func stop() throws {
    stopLock.lock()
    defer { stopLock.unlock() }
    if lock.withLock({ cleanupComplete }) { return }
    var firstError: Error?
    attempt(.publicationRestore, completed: \.publicationRestored, firstError: &firstError) {
      guard FileManager.default.fileExists(atPath: publicationURL.path) else { return }
      guard try Data(contentsOf: publicationURL) == replacementPublication else { return }
      try Self.atomicWrite(originalPublication, to: publicationURL, mode: 0o600)
    }
    attempt(.listenerClose, completed: \.listenerClosed, firstError: &firstError) {
      let descriptor = lock.withLock { () -> Int32 in
        let descriptor = listener
        listener = -1
        return descriptor
      }
      if descriptor >= 0 {
        _ = Darwin.shutdown(descriptor, SHUT_RDWR)
        guard Darwin.close(descriptor) == 0 else { throw Self.proxyError("listener close") }
      }
    }
    if lock.withLock({ listenerClosed }) {
      attempt(.clientClose, completed: \.connectionsClosed, firstError: &firstError) {
        let descriptors = lock.withLock { () -> Set<Int32> in
          let descriptors = activeDescriptors
          activeDescriptors.removeAll()
          return descriptors
        }
        for descriptor in descriptors {
          _ = Darwin.shutdown(descriptor, SHUT_RDWR)
          Darwin.close(descriptor)
        }
        guard connectionGroup.wait(timeout: .now() + 0.5) == .success else {
          throw Self.proxyError("client shutdown deadline")
        }
      }
    }
    if lock.withLock({ listenerClosed && connectionsClosed }) {
      attempt(.socketRemoval, completed: \.socketRemoved, firstError: &firstError) {
        if FileManager.default.fileExists(atPath: socketURL.path) {
          try FileManager.default.removeItem(at: socketURL)
        }
      }
    }
    if lock.withLock({ socketRemoved }) {
      attempt(.directoryRemoval, completed: \.directoryRemoved, firstError: &firstError) {
        if FileManager.default.fileExists(atPath: socketDirectoryURL.path) {
          try FileManager.default.removeItem(at: socketDirectoryURL)
        }
      }
    }
    lock.withLock {
      cleanupComplete =
        publicationRestored && listenerClosed && connectionsClosed
        && socketRemoved && directoryRemoved
    }
    if let firstError { throw firstError }
  }

  deinit {
    try? stop()
  }

  private func acceptConnections() {
    while true {
      let descriptor = lock.withLock { listener }
      if descriptor < 0 { return }
      let client = Darwin.accept(descriptor, nil, nil)
      if client < 0 {
        if lock.withLock({ listenerClosed }) { return }
        continue
      }
      let accepted = lock.withLock { () -> Bool in
        guard !listenerClosed else { return false }
        activeDescriptors.insert(client)
        connectionGroup.enter()
        return true
      }
      guard accepted else {
        Darwin.close(client)
        return
      }
      DispatchQueue.global().async { [self] in
        defer { connectionGroup.leave() }
        handle(client: client)
      }
    }
  }

  private func handle(client: Int32) {
    defer { closeTracked(client) }
    guard let upstream = try? Self.connect(to: upstreamSocketURL) else { return }
    guard track(upstream) else {
      Darwin.close(upstream)
      return
    }
    defer { closeTracked(upstream) }
    guard
      let hello = try? Self.readLine(from: client),
      (try? Self.write(hello, to: upstream)) != nil,
      let challenge = try? Self.readLine(from: upstream),
      (try? Self.write(challenge, to: client)) != nil,
      let submission = try? Self.readLine(from: client),
      (try? Self.write(submission, to: upstream)) != nil,
      let receipt = try? Self.readLine(from: upstream)
    else { return }
    lock.withLock { admissions += 1 }
    usleep(receiptDelayMicroseconds)
    try? Self.write(receipt, to: client)
  }

  private func track(_ descriptor: Int32) -> Bool {
    lock.withLock {
      guard !listenerClosed else { return false }
      activeDescriptors.insert(descriptor)
      return true
    }
  }

  private func closeTracked(_ descriptor: Int32) {
    let shouldClose = lock.withLock { activeDescriptors.remove(descriptor) != nil }
    if shouldClose { Darwin.close(descriptor) }
  }

  private func attempt(
    _ boundary: SSHRemoteCWDReceiptProxyCleanupBoundary,
    completed: ReferenceWritableKeyPath<SSHRemoteCWDReceiptDelayProxy, Bool>,
    firstError: inout Error?,
    operation: () throws -> Void
  ) {
    guard !lock.withLock({ self[keyPath: completed] }) else { return }
    do {
      try cleanupFault(boundary)
      try operation()
      lock.withLock { self[keyPath: completed] = true }
    } catch {
      firstError = firstError ?? error
    }
  }

  private static func listen(at url: URL) throws -> Int32 {
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw proxyError("socket") }
    do {
      try configureNoSignal(descriptor)
      var address = try socketAddress(path: url.path)
      let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bound == 0, Darwin.listen(descriptor, 8) == 0 else { throw proxyError("listen") }
      guard chmod(url.path, 0o600) == 0 else { throw proxyError("chmod") }
      return descriptor
    } catch {
      Darwin.close(descriptor)
      throw error
    }
  }

  private static func connect(to url: URL) throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw proxyError("upstream socket") }
    do {
      try configureNoSignal(descriptor)
      var address = try socketAddress(path: url.path)
      let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard connected == 0 else { throw proxyError("upstream connect") }
      return descriptor
    } catch {
      Darwin.close(descriptor)
      throw error
    }
  }

  private static func socketAddress(path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw proxyError("socket path")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      destination.copyBytes(from: bytes.map(UInt8.init(bitPattern:)))
    }
    return address
  }

  private static func configureNoSignal(_ descriptor: Int32) throws {
    var enabled: Int32 = 1
    guard
      setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled,
        socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
    else { throw proxyError("socket option") }
  }

  private static func readLine(from descriptor: Int32) throws -> Data {
    var data = Data()
    var byte: UInt8 = 0
    while data.count <= 16_384 {
      let count = Darwin.read(descriptor, &byte, 1)
      guard count == 1 else { throw proxyError("read") }
      data.append(byte)
      if byte == 0x0A { return data }
    }
    throw proxyError("oversized line")
  }

  private static func write(_ data: Data, to descriptor: Int32) throws {
    try data.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
        guard count > 0 else { throw proxyError("write") }
        offset += count
      }
    }
  }

  private static func atomicWrite(_ data: Data, to url: URL, mode: mode_t) throws {
    let temporary = url.deletingLastPathComponent().appendingPathComponent(
      ".publication-proxy-\(UUID().uuidString)")
    let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, mode)
    guard descriptor >= 0 else { throw proxyError("publication open") }
    do {
      try write(data, to: descriptor)
      guard fsync(descriptor) == 0 else { throw proxyError("publication sync") }
      guard Darwin.close(descriptor) == 0 else { throw proxyError("publication close") }
      guard rename(temporary.path, url.path) == 0 else { throw proxyError("publication rename") }
    } catch {
      Darwin.close(descriptor)
      unlink(temporary.path)
      throw error
    }
  }

  private static func proxyError(_ operation: String) -> Error {
    SSHOpenSSHFixture.FixtureError.unavailable("remote cwd proxy \(operation) failed: \(errno)")
  }
}

extension SSHRemoteCapabilityAcceptanceFixture {
  func installDelayedReceiptProxy(milliseconds: Int) throws -> SSHRemoteCWDReceiptDelayProxy {
    guard milliseconds > 50 else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("receipt delay must exceed deadline")
    }
    let namespace = remoteHomeURL.appendingPathComponent(".ibudo/remote-cwd-v1")
    let socketDirectory = URL(filePath: "/private/tmp").appendingPathComponent(
      "ibudo-cwd-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(
      at: socketDirectory,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    let socket = socketDirectory.appendingPathComponent("proxy.sock")
    do {
      return try SSHRemoteCWDReceiptDelayProxy(
        namespaceURL: namespace,
        socketURL: socket,
        socketDirectoryURL: socketDirectory,
        receiptDelayMilliseconds: milliseconds
      )
    } catch {
      try? FileManager.default.removeItem(at: socketDirectory)
      throw error
    }
  }
}

extension SSHRemoteCWDAcceptanceFixture {
  func assertReporterTimeoutAfterAdmissionRetriesUnchangedCWD() async throws {
    let startup =
      "[ -r \"$HOME/.ibudo/shell-integration/ibudo.bash\" ] && . \"$HOME/.ibudo/shell-integration/ibudo.bash\"\n"
    try Data(startup.utf8).write(
      to: capability.remoteHomeURL.appendingPathComponent(".bashrc"), options: .atomic)
    let session = try await startSession(index: 0)
    let process = try SSHRemoteCWDInteractiveProcess(
      invocation: session.launch.argv,
      environment: session.launch.childEnvironment,
      remoteCommand: SSHRemoteCWDAcceptanceShell.bash.remoteCommand(
        home: capability.remoteHomeURL.path),
      outputDirectoryURL: capability.temporaryDirectoryURL
    )
    try process.send("PROMPT_COMMAND=; printf 'IBUDO_TIMEOUT_BASELINE\\n'\n")
    _ = try await process.waitForMarker("IBUDO_TIMEOUT_BASELINE")
    try await waitForRemoteCWD(
      capability.remoteHomeURL.path,
      paneID: session.paneID,
      registry: session.registry
    )

    let proxy = try capability.installDelayedReceiptProxy(milliseconds: 100)
    defer { try? proxy.stop() }
    let socketMode =
      try FileManager.default.attributesOfItem(atPath: proxy.socketURL.path)[
        .posixPermissions] as? NSNumber
    let socketOwner =
      try FileManager.default.attributesOfItem(atPath: proxy.socketURL.path)[
        .ownerAccountID] as? NSNumber
    let directoryAttributes = try FileManager.default.attributesOfItem(
      atPath: proxy.socketDirectoryURL.path)
    let publicationMode =
      try FileManager.default.attributesOfItem(
        atPath: proxy.publicationURL.path)[.posixPermissions] as? NSNumber
    let publicationOwner =
      try FileManager.default.attributesOfItem(
        atPath: proxy.publicationURL.path)[.ownerAccountID] as? NSNumber
    XCTAssertEqual(socketMode?.intValue, 0o600)
    XCTAssertEqual(socketOwner?.uint32Value, geteuid())
    XCTAssertEqual(
      (directoryAttributes[.posixPermissions] as? NSNumber)?.intValue,
      0o700
    )
    XCTAssertEqual(
      (directoryAttributes[.ownerAccountID] as? NSNumber)?.uint32Value,
      geteuid()
    )
    XCTAssertEqual(publicationMode?.intValue, 0o600)
    XCTAssertEqual(publicationOwner?.uint32Value, geteuid())

    let directory = capability.remoteHomeURL.appendingPathComponent("timeout-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let reportCommand =
      "cd \"$HOME/timeout-cwd\"; "
      + "__ibudo_t0=$(/usr/bin/perl -MTime::HiRes=time -e 'printf \"%.6f\", time'); "
      + "__ibudo_remote_cwd_report; "
      + "__ibudo_t1=$(/usr/bin/perl -MTime::HiRes=time -e 'printf \"%.6f\", time'); "
      + "/usr/bin/perl -e 'printf \"IBUDO_REPORT_MS=%.3f IBUDO_TIMEOUT_DONE\\n\", "
      + "1000*($ARGV[1]-$ARGV[0])' \"$__ibudo_t0\" \"$__ibudo_t1\"\n"
    try process.send(
      reportCommand
    )
    let output = try await process.waitForPattern(#"IBUDO_REPORT_MS=[0-9]+\.[0-9]+"#)
    let elapsed = try parseLatencyMilliseconds(output)
    XCTAssertGreaterThan(elapsed, 35)
    XCTAssertLessThan(elapsed, 150)
    try await waitForAdmissions(1, proxy: proxy)
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)
    let first = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    XCTAssertEqual(first.reportSequence, 1)

    try process.send("PROMPT_COMMAND=__ibudo_remote_cwd_report\n")
    try await waitForAdmissions(2, proxy: proxy)
    try process.send(":\n")
    try await waitForAdmissions(3, proxy: proxy)
    let retried = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    XCTAssertEqual(retried.location.path, directory.path)
    XCTAssertEqual(retried.reporterInstanceID, first.reporterInstanceID)
    XCTAssertEqual(retried.reportSequence, first.reportSequence)

    try process.send("PROMPT_COMMAND=; exit\n")
    _ = try process.finish()
    try await Task.sleep(for: .milliseconds(120))
    try proxy.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: proxy.socketURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: proxy.socketDirectoryURL.path))
    XCTAssertEqual(try Data(contentsOf: proxy.publicationURL), proxy.originalPublication)
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
    try await waitForRemoval(proxy.publicationURL)
  }

  private func waitForAdmissions(
    _ expected: Int,
    proxy: SSHRemoteCWDReceiptDelayProxy
  ) async throws {
    for _ in 0..<500 {
      if proxy.admittedConnectionCount >= expected { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("delayed receipt admission unavailable")
  }

  private func waitForRemoval(_ url: URL) async throws {
    for _ in 0..<500 {
      if !FileManager.default.fileExists(atPath: url.path) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("remote cwd publication was not removed")
  }
}
