import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

protocol LocalControlEndpointLifecycle: AnyObject {
  var socketPath: String { get }

  func stop()
}

final class LocalControlSocketServer: @unchecked Sendable {
  enum ServerError: Error, Equatable {
    case socketPathTooLong
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case peerCredentialsUnavailable(Int32)
    case peerUserMismatch
    case requestTooLarge
    case invalidUTF8
    case timeout
    case emptyRequest
  }

  typealias Handler = @Sendable (Data) async throws -> Data
  typealias RejectionRecorder = @Sendable (LocalControlResponse) async -> Void

  // Bounded source comments can expand sixfold when JSON escapes control characters.
  static let maxRequestBytes = 512 * 1024
  static let maxResponseBytes = 512 * 1024

  let socketPath: String
  private let expectedPeerUserID: uid_t
  private let readDeadline: TimeInterval
  private let dispatchDeadline: TimeInterval
  private let configureAcceptedClient: @Sendable (Int32) throws -> Void
  private let rejectionRecorder: RejectionRecorder
  private let handler: Handler
  private let lock = NSLock()
  private var listenFileDescriptor: Int32 = -1
  private var acceptQueue: DispatchQueue?
  private var isStopping = false
  private var ownsSocketPath = false

  init(
    socketPath: String,
    expectedPeerUserID: uid_t = getuid(),
    readDeadline: TimeInterval = 2,
    dispatchDeadline: TimeInterval = 2,
    configureAcceptedClient: (@Sendable (Int32) throws -> Void)? = nil,
    rejectionRecorder: @escaping RejectionRecorder = { _ in },
    handler: @escaping Handler
  ) {
    self.socketPath = socketPath
    self.expectedPeerUserID = expectedPeerUserID
    self.readDeadline = readDeadline
    self.dispatchDeadline = dispatchDeadline
    self.configureAcceptedClient =
      configureAcceptedClient ?? LocalControlSocketServer.disableSIGPIPE
    self.rejectionRecorder = rejectionRecorder
    self.handler = handler
  }

  deinit {
    stop()
  }

  func start() async throws {
    try startSync()
  }

  func startSync() throws {
    guard LocalControlDiscoveryStore.socketPathFitsDarwinLimit(socketPath) else {
      throw ServerError.socketPathTooLong
    }

    let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fileDescriptor >= 0 else {
      throw ServerError.socketFailed(errno)
    }

    do {
      try bindSocket(fileDescriptor)
      markSocketPathOwned()
      guard listen(fileDescriptor, SOMAXCONN) == 0 else {
        throw ServerError.listenFailed(errno)
      }
      lock.lock()
      listenFileDescriptor = fileDescriptor
      isStopping = false
      let queue = DispatchQueue(label: "ibudo.local-control.accept.\(UUID().uuidString)")
      acceptQueue = queue
      lock.unlock()
      queue.async { [weak self] in
        self?.acceptLoop()
      }
    } catch {
      close(fileDescriptor)
      removeOwnedSocketPath()
      throw error
    }
  }

  func stop() {
    lock.lock()
    isStopping = true
    let descriptor = listenFileDescriptor
    listenFileDescriptor = -1
    lock.unlock()

    if descriptor >= 0 {
      shutdown(descriptor, SHUT_RDWR)
      close(descriptor)
    }
    removeOwnedSocketPath()
  }

  static func sendOneRequest(to socketPath: String, request: Data) async throws
    -> LocalControlResponse
  {
    try await Task.detached {
      let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fileDescriptor >= 0 else {
        throw ServerError.socketFailed(errno)
      }
      defer { close(fileDescriptor) }
      try disableSIGPIPE(on: fileDescriptor)

      try withSockaddr(path: socketPath) { pointer, length in
        guard connect(fileDescriptor, pointer, length) == 0 else {
          throw ServerError.connectFailed(errno)
        }
      }

      try writeAll(request, to: fileDescriptor)
      shutdown(fileDescriptor, SHUT_WR)
      let data = try readBoundedObject(
        from: fileDescriptor,
        maxBytes: maxResponseBytes,
        timeout: 2
      )
      return try JSONDecoder.localControl.decode(LocalControlResponse.self, from: data)
    }.value
  }

  private func bindSocket(_ fileDescriptor: Int32) throws {
    try Self.withSockaddr(path: socketPath) { pointer, length in
      guard bind(fileDescriptor, pointer, length) == 0 else {
        throw ServerError.bindFailed(errno)
      }
    }
  }

  private func acceptLoop() {
    while true {
      lock.lock()
      let stopping = isStopping
      let descriptor = listenFileDescriptor
      lock.unlock()
      if stopping || descriptor < 0 {
        return
      }

      let clientDescriptor = accept(descriptor, nil, nil)
      if clientDescriptor < 0 {
        if errno == EBADF || errno == EINVAL {
          return
        }
        continue
      }

      do {
        try configureAcceptedClient(clientDescriptor)
      } catch {
        close(clientDescriptor)
        continue
      }
      Task.detached { [weak self] in
        guard let self else {
          close(clientDescriptor)
          return
        }
        await self.handleConnection(clientDescriptor)
      }
    }
  }

  private func handleConnection(_ fileDescriptor: Int32) async {
    defer { close(fileDescriptor) }

    let response: Data
    do {
      try validatePeer(fileDescriptor)
      let request = try Self.readBoundedObject(
        from: fileDescriptor,
        maxBytes: Self.maxRequestBytes,
        timeout: readDeadline
      )
      response = try await dispatchWithDeadline(request)
    } catch ServerError.timeout {
      response = await socketFailure(code: .timeout)
    } catch ServerError.requestTooLarge {
      response = await socketFailure(code: .invalidRequest)
    } catch ServerError.invalidUTF8, ServerError.emptyRequest {
      response = await socketFailure(code: .invalidJSON)
    } catch ServerError.peerUserMismatch, ServerError.peerCredentialsUnavailable {
      response = await socketFailure(
        code: .unauthorizedSource,
        diagnosticCode: "peer_user_mismatch"
      )
    } catch let requestError as LocalControlRequestError {
      response = await socketFailure(
        code: requestError.code,
        diagnosticCode: requestError.diagnosticCode,
        detail: requestError.detail
      )
    } catch {
      response = await socketFailure(code: .controlUnavailable)
    }

    do {
      try Self.writeAll(response.prefix(Self.maxResponseBytes), to: fileDescriptor)
    } catch {
      await rejectionRecorder(.failure(
        requestID: (try? JSONDecoder().decode(LocalControlResponse.self, from: response))?.requestID,
        code: .controlUnavailable, diagnosticCode: "response_write_failed"))
    }
    shutdown(fileDescriptor, SHUT_RDWR)
  }

  private func validatePeer(_ fileDescriptor: Int32) throws {
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fileDescriptor, &uid, &gid) == 0 else {
      throw ServerError.peerCredentialsUnavailable(errno)
    }
    guard uid == expectedPeerUserID else {
      throw ServerError.peerUserMismatch
    }
  }

  private func dispatchWithDeadline(_ request: Data) async throws -> Data {
    let result = try await LocalControlDeadlineRace.run(
      timeout: dispatchDeadline,
      operation: { [handler] in try await handler(request) }
    )
    guard result.count <= Self.maxResponseBytes else {
      return await socketFailure(
        code: .responseTooLarge,
        requestID: LocalControlRequest.safeRequestID(from: request)
      )
    }
    return result
  }

  private func socketFailure(
    code: LocalControlErrorCode,
    requestID: String? = nil,
    diagnosticCode: String? = nil,
    detail: String? = nil
  ) async -> Data {
    let response = LocalControlResponse.failure(
      requestID: requestID,
      code: code,
      diagnosticCode: diagnosticCode,
      detail: detail
    )
    await rejectionRecorder(response)
    return response.encoded()
  }

  private func removeOwnedSocketPath() {
    lock.lock()
    let shouldRemove = ownsSocketPath
    ownsSocketPath = false
    lock.unlock()

    if shouldRemove {
      try? FileManager.default.removeItem(atPath: socketPath)
    }
  }

  private func markSocketPathOwned() {
    lock.lock()
    ownsSocketPath = true
    lock.unlock()
  }

  static func disableSIGPIPE(on fileDescriptor: Int32) throws {
    var noSignal: Int32 = 1
    guard
      setsockopt(
        fileDescriptor,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &noSignal,
        socklen_t(MemoryLayout<Int32>.size)
      ) == 0
    else {
      throw ServerError.socketFailed(errno)
    }
  }

  static func readBoundedObject(
    from fileDescriptor: Int32,
    maxBytes: Int,
    timeout: TimeInterval
  ) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      let remainingMS = Int32(max(0, deadline.timeIntervalSinceNow * 1_000))
      guard remainingMS > 0 else {
        throw ServerError.timeout
      }
      var pollDescriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
      let pollResult = poll(&pollDescriptor, 1, remainingMS)
      guard pollResult > 0 else {
        if pollResult == 0 {
          throw ServerError.timeout
        }
        throw ServerError.socketFailed(errno)
      }

      let count = read(fileDescriptor, &buffer, buffer.count)
      if count == 0 {
        break
      }
      guard count > 0 else {
        throw ServerError.socketFailed(errno)
      }
      data.append(buffer, count: count)
      guard data.count <= maxBytes else {
        throw ServerError.requestTooLarge
      }
    }

    guard !data.isEmpty else {
      throw ServerError.emptyRequest
    }
    guard String(data: data, encoding: .utf8) != nil else {
      throw ServerError.invalidUTF8
    }
    return data
  }

  static func writeAll(_ data: some DataProtocol, to fileDescriptor: Int32) throws {
    let bytes = Array(data)
    var written = 0
    while written < bytes.count {
      let count = bytes.withUnsafeBufferPointer { pointer in
        write(fileDescriptor, pointer.baseAddress!.advanced(by: written), bytes.count - written)
      }
      guard count > 0 else {
        throw ServerError.socketFailed(errno)
      }
      written += count
    }
  }

  static func withSockaddr<Result>(
    path: String,
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Result
  ) throws -> Result {
    guard LocalControlDiscoveryStore.socketPathFitsDarwinLimit(path) else {
      throw ServerError.socketPathTooLong
    }

    var address = sockaddr_un()
    let pathBytes = Array(path.utf8)
    let sunPathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
    let length = socklen_t(sunPathOffset + pathBytes.count + 1)
    address.sun_len = UInt8(length)
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
      for index in pathBytes.indices {
        rawBuffer[index] = pathBytes[index]
      }
      rawBuffer[pathBytes.count] = 0
    }

    return try withUnsafePointer(to: &address) { pointer in
      try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        try body($0, length)
      }
    }
  }
}

private final class LocalControlDeadlineRace<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = false
  private var handlerTask: Task<T, Error>?
  private var timeoutTask: Task<Void, Error>?

  static func run(
    timeout: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    let race = LocalControlDeadlineRace<T>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        race.start(timeout: timeout, operation: operation, continuation: continuation)
      }
    } onCancel: {
      race.cancel()
    }
  }

  private func start(
    timeout: TimeInterval,
    operation: @escaping @Sendable () async throws -> T,
    continuation: CheckedContinuation<T, Error>
  ) {
    handlerTask = Task.detached {
      try await operation()
    }
    timeoutTask = Task.detached {
      try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
      throw LocalControlSocketServer.ServerError.timeout
    }

    Task.detached { [weak self, handlerTask] in
      guard let self, let handlerTask else {
        return
      }
      do {
        self.complete(.success(try await handlerTask.value), continuation: continuation)
      } catch {
        self.complete(.failure(error), continuation: continuation)
      }
    }
    Task.detached { [weak self, timeoutTask] in
      guard let self, let timeoutTask else {
        return
      }
      do {
        try await timeoutTask.value
      } catch {
        self.complete(.failure(error), continuation: continuation)
      }
    }
  }

  private func complete(_ result: Result<T, Error>, continuation: CheckedContinuation<T, Error>) {
    lock.lock()
    guard !completed else {
      lock.unlock()
      return
    }
    completed = true
    let handlerTask = handlerTask
    let timeoutTask = timeoutTask
    lock.unlock()

    handlerTask?.cancel()
    timeoutTask?.cancel()
    continuation.resume(with: result)
  }

  private func cancel() {
    lock.lock()
    completed = true
    let handlerTask = handlerTask
    let timeoutTask = timeoutTask
    lock.unlock()

    handlerTask?.cancel()
    timeoutTask?.cancel()
  }
}

extension LocalControlSocketServer: LocalControlEndpointLifecycle {}

final class LocalControlEndpointRuntime: LocalControlEndpointLifecycle {
  typealias ServerFactory = (
    LocalControlDiscoveryStore.Publication,
    @escaping LocalControlSocketServer.Handler,
    @escaping LocalControlSocketServer.RejectionRecorder
  ) -> LocalControlSocketServer

  private let store: LocalControlDiscoveryStore
  private var publication: LocalControlDiscoveryStore.Publication
  private let server: LocalControlSocketServer
  let reads: LocalControlReads

  @MainActor
  static func start(
    store: LocalControlDiscoveryStore,
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    dispatcher: ActionDispatcher,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    bundleID: String,
    pid: Int32,
    capabilities: [String],
    actions: [String],
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot =
      { TerminalContextProviderStore().snapshot() },
    nvimLifecycle: LocalControlNvimProviderLifecycle = LocalControlNvimProviderLifecycle(),
    tmuxLifecycle: LocalControlTmuxIdentityLifecycle = LocalControlTmuxIdentityLifecycle(),
    contextPreflight: LocalControlContextReadPreflight? = nil,
    sshProfilesSnapshot: @escaping @MainActor () -> SSHProfilesRuntimeSnapshot = {
      .initialLoading
    },
    remoteServers: @escaping @MainActor () -> RemoteServersRuntime? = { nil },
    runAction: LocalControlActionRunner? = nil,
    runActionAsync: LocalControlAsyncActionRunner? = nil,
    makeServer: ServerFactory = { publication, handler, rejectionRecorder in
      LocalControlSocketServer(
        socketPath: publication.socketPath,
        rejectionRecorder: rejectionRecorder,
        handler: handler
      )
    }
  ) throws -> LocalControlEndpointRuntime {
    let publications = try store.preparePublications(
      appBootID: identity.appBootID,
      instanceID: identity.instanceID,
      bundleID: bundleID,
      pid: pid,
      capabilities: capabilities,
      actions: actions
    )
    let reads = LocalControlReads()
    let endpoint = LocalControlEndpoint(
      identity: identity,
      workspaceStore: workspaceStore,
      bundleID: bundleID,
      pid: pid,
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: workspaceStore,
          identity: identity,
          terminalContextProviders: terminalContextProviders
        ),
        dispatcher: dispatcher,
        runAction: runAction,
        runActionAsync: runActionAsync
      ),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: runtimeTraceRecorder,
        identity: identity
      ),
      nvimTraceRecorder: NvimRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder),
      tmuxTraceRecorder: TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder),
      nvimLifecycle: nvimLifecycle,
      tmuxLifecycle: tmuxLifecycle,
      contextPreflight: contextPreflight,
      sshProfilesSnapshot: sshProfilesSnapshot,
      reads: reads,
      remoteServers: remoteServers
    )
    let handler: LocalControlSocketServer.Handler = { data in
      try Task.checkCancellation()
      guard !Task.isCancelled else {
        return LocalControlResponse.failure(requestID: nil, code: .timeout).encoded()
      }
      if let cancelledResponse = await MainActor.run(body: { () -> Data? in
        guard Task.isCancelled else {
          return nil
        }
        return LocalControlResponse.failure(requestID: nil, code: .timeout).encoded()
      }) {
        return cancelledResponse
      }
      return await endpoint.handleAsync(data)
    }
    let rejectionRecorder = LocalControlTraceRecorder(
      runtimeTraceRecorder: runtimeTraceRecorder,
      identity: identity
    )
    let recordRejection: LocalControlSocketServer.RejectionRecorder = { response in
      await MainActor.run {
        rejectionRecorder.recordTransportRejection(response)
      }
    }
    var lastError: Error?
    for publication in publications {
      let server = makeServer(publication, handler, recordRejection)
      do {
        try server.startSync()
        try store.publish(publication)
        return LocalControlEndpointRuntime(
          store: store, publication: publication, server: server, reads: reads)
      } catch {
        server.stop()
        LocalControlTraceRecorder(
          runtimeTraceRecorder: runtimeTraceRecorder,
          identity: identity
        ).recordLifecycleFailure(error)
        lastError = error
      }
    }
    throw lastError ?? LocalControlDiscoveryStore.StartupError.noUsableRuntimeDirectory
  }

  @MainActor
  init(
    store: LocalControlDiscoveryStore,
    publication: LocalControlDiscoveryStore.Publication,
    server: LocalControlSocketServer,
    reads: LocalControlReads = LocalControlReads()
  ) {
    self.reads = reads
    self.store = store
    self.publication = publication
    self.server = server
  }

  deinit {
    stop()
  }

  var socketPath: String {
    publication.socketPath
  }

  func stop() {
    server.stop()
    store.cleanUp(publication)
  }

  func republish(appBootID: String) {
    publication = store.republish(publication, appBootID: appBootID)
  }
}
