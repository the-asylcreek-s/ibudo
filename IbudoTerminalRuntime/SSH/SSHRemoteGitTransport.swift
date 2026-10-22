import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

actor SSHRemoteGitTransport {
  private enum Completion {
    case git(CheckedContinuation<GitRemoteResponse, Error>)
    case github(CheckedContinuation<GitHubRemoteResponse, Error>)
    func fail(_ error: Error) {
      switch self {
      case .git(let c): c.resume(throwing: error)
      case .github(let c): c.resume(throwing: error)
      }
    }
  }
  private struct Pending {
    let completion: Completion
    let onStart: @Sendable () -> Void
    let stdoutLimit: Int
    let stderrLimit: Int
    var stdout = Data()
    var stderr = Data()
    var didStart = false
    var dispatched = false
    var cancelled = false
    var inputSequence: UInt64 = 1
    var outputSequence: UInt64 = 1
  }

  private let io: any SSHRemoteHelperStreamingHandle
  private let handshake: SSHRemoteCapabilityProtocolTransport
  private let generation: SSHCapabilityConnectionGeneration
  private var pending: [RemoteCapabilityRequestID: Pending] = [:]
  private var timers: [RemoteCapabilityRequestID: Task<Void, Never>] = [:]
  private var reader: Task<Void, Never>?
  private var writer: Task<Void, Error>?
  private var closed = false
  private(set) var supportsGitHub = false

  init(
    paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration,
    platform: SSHRemoteHelperPlatform, buildDigest: String,
    io: any SSHRemoteHelperStreamingHandle
  ) {
    self.io = io
    self.generation = generation
    handshake = SSHRemoteCapabilityProtocolTransport(
      paneContentID: paneContentID, generation: generation, transport: .git,
      platform: platform, buildDigest: buildDigest, io: io)
  }

  deinit {
    reader?.cancel()
    io.cancel()
  }

  func start() async throws {
    supportsGitHub = try await handshake.startGit().contains(.githubHTTP)
    reader = Task { [weak self] in await self?.read() }
  }

  func perform(
    _ request: GitRemoteRequest, input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    guard !closed, !generation.isEnded else { throw GitRemoteTransportError.unavailable }
    guard pending.count < 8 else { throw GitRemoteTransportError.unavailable }
    guard input.count <= GitRemoteLimits.maximumInputBytes,
      input.count == (request.inputBytes ?? 0)
    else { throw GitRemoteTransportError.tooLarge }
    try Task.checkCancellation()
    let id = try RemoteCapabilityRequestID("git-\(UUID().uuidString)")
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending[id] = Pending(
          completion: .git(continuation), onStart: onStart,
          stdoutLimit: Int(min(request.stdoutLimit ?? 0, UInt64(Int.max))),
          stderrLimit: Int(min(request.stderrLimit ?? 0, UInt64(Int.max))))
        timers[id] = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds((request.timeoutMS ?? 30_000) + 5_000))
          guard !Task.isCancelled else { return }
          await self?.end()
        }
        Task { await send(try? JSONEncoder().encode(request), input: input, id: id) }
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }

  func performGitHub(_ request: GitHubRemoteRequest, input: Data) async throws
    -> GitHubRemoteResponse
  {
    guard !closed, !generation.isEnded, supportsGitHub, pending.count < 8 else {
      throw GitRemoteTransportError.unavailable
    }
    guard input.count <= 1_048_576, input.count == (request.inputBytes ?? 0),
      (request.responseLimit ?? 0) <= 8_388_608, (request.responseLimit ?? 0) >= 0
    else { throw GitRemoteTransportError.tooLarge }
    try Task.checkCancellation()
    let payload = try JSONEncoder().encode(request)
    let id = try RemoteCapabilityRequestID("github-\(UUID().uuidString)")
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending[id] = Pending(
          completion: .github(continuation), onStart: {},
          stdoutLimit: request.responseLimit ?? 0, stderrLimit: 0)
        timers[id] = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds((request.timeoutMS ?? 15_000) + 5_000))
          guard !Task.isCancelled else { return }
          await self?.end()
        }
        Task { await send(payload, input: input, id: id) }
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }

  private func send(_ payload: Data?, input: Data, id: RemoteCapabilityRequestID) async {
    do {
      guard pending[id] != nil, let payload else { return }
      pending[id]?.dispatched = true
      try await write(.request, id: id, sequence: 0, payload: payload)
      var offset = 0
      while offset < input.count, pending[id]?.cancelled == false {
        let end = min(offset + GitRemoteLimits.chunkBytes, input.count)
        try await sendInput(
          .event, id: id,
          payload: JSONEncoder().encode(
            GitRemoteEvent(kind: "stdin", data: input.subdata(in: offset..<end))))
        offset = end
      }
    } catch { await end() }
  }

  private func cancel(_ id: RemoteCapabilityRequestID) async {
    guard pending[id] != nil, pending[id]?.cancelled == false else { return }
    if pending[id]?.dispatched == false {
      pending.removeValue(forKey: id)?.completion.fail(CancellationError())
      timers.removeValue(forKey: id)?.cancel()
      return
    }
    pending[id]?.cancelled = true
    timers[id]?.cancel()
    timers[id] = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      await self?.end()
    }
    do { try await sendInput(.cancellation, id: id, payload: Data()) } catch { await end() }
  }

  private func sendInput(
    _ kind: RemoteCapabilityMessageKind, id: RemoteCapabilityRequestID, payload: Data
  ) async throws {
    guard let sequence = pending[id]?.inputSequence else { return }
    pending[id]?.inputSequence += 1
    try await write(kind, id: id, sequence: sequence, payload: payload)
  }

  private func write(
    _ kind: RemoteCapabilityMessageKind, id: RemoteCapabilityRequestID,
    sequence: UInt64, payload: Data
  ) async throws {
    var data = try JSONEncoder().encode(
      RemoteCapabilityFrame(
        protocolVersion: 1, channel: .git, requestID: id, sequence: sequence,
        messageKind: kind, payload: payload))
    data.append(0x0A)
    guard data.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes else {
      throw GitRemoteTransportError.tooLarge
    }
    let previous = writer
    let task = Task { [io] in
      try await previous?.value
      try await io.write(data)
    }
    writer = task
    try await task.value
  }

  private func read() async {
    var buffer = Data()
    do {
      while !closed, let chunk = try await io.read(maxBytes: 64 * 1024), !chunk.isEmpty {
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
          let line = Data(buffer[..<newline])
          buffer.removeSubrange(...newline)
          guard line.count < SSHRemoteCapabilityProtocolLimits.maximumFrameBytes,
            try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(line)
          else { throw GitRemoteTransportError.protocolFailure }
          try receive(JSONDecoder().decode(RemoteCapabilityFrame.self, from: line))
        }
        guard buffer.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes else {
          throw GitRemoteTransportError.tooLarge
        }
      }
    } catch {}
    await end()
  }

  private func receive(_ frame: RemoteCapabilityFrame) throws {
    guard !generation.isEnded, frame.protocolVersion == 1, frame.channel == .git,
      var request = pending[frame.requestID], frame.sequence == request.outputSequence
    else { throw GitRemoteTransportError.protocolFailure }
    request.outputSequence += 1
    if frame.messageKind == .event {
      let event = try JSONDecoder().decode(GitRemoteEvent.self, from: frame.payload)
      switch event.kind {
      case "started":
        guard case .git = request.completion, !request.didStart else {
          throw GitRemoteTransportError.protocolFailure
        }
        request.didStart = true
        request.onStart()
      case "body":
        guard case .github = request.completion, let data = event.data,
          data.count <= GitRemoteLimits.chunkBytes,
          data.count <= request.stdoutLimit - request.stdout.count
        else { throw GitRemoteTransportError.protocolFailure }
        request.stdout.append(data)
      case "stdout", "stderr":
        guard case .git = request.completion, request.didStart, let data = event.data,
          data.count <= GitRemoteLimits.chunkBytes
        else {
          throw GitRemoteTransportError.protocolFailure
        }
        if event.kind == "stdout" {
          guard data.count <= request.stdoutLimit - request.stdout.count else {
            throw GitRemoteTransportError.tooLarge
          }
          request.stdout.append(data)
        } else {
          guard data.count <= request.stderrLimit - request.stderr.count else {
            throw GitRemoteTransportError.tooLarge
          }
          request.stderr.append(data)
        }
      default: throw GitRemoteTransportError.protocolFailure
      }
      pending[frame.requestID] = request
    } else {
      guard frame.messageKind == .response else { throw GitRemoteTransportError.protocolFailure }

      switch request.completion {
      case .git(let continuation):
        let result = try JSONDecoder().decode(GitRemoteResult.self, from: frame.payload)
        guard result.didStart == request.didStart else {
          throw GitRemoteTransportError.protocolFailure
        }
        pending[frame.requestID] = nil
        timers.removeValue(forKey: frame.requestID)?.cancel()
        continuation.resume(
          returning: GitRemoteResponse(
            result: result, stdout: request.stdout, stderr: request.stderr))
      case .github(let continuation):
        let result = try JSONDecoder().decode(GitHubRemoteResult.self, from: frame.payload)
        pending[frame.requestID] = nil
        timers.removeValue(forKey: frame.requestID)?.cancel()
        continuation.resume(returning: GitHubRemoteResponse(result: result, body: request.stdout))
      }
    }
  }

  var isClosed: Bool { closed || generation.isEnded }

  func end() async {
    guard !closed else { return }
    closed = true
    reader?.cancel()
    reader = nil
    for timer in timers.values { timer.cancel() }
    timers.removeAll()
    for request in pending.values {
      request.completion.fail(
        GitRemoteTransportError.interrupted(
          didStart: request.didStart, dispatched: request.dispatched))
    }
    pending.removeAll()
    await io.closeStdin()
    _ = await io.waitUntilExit(before: .now.advanced(by: .seconds(2)))
    io.cancel()
  }
}
