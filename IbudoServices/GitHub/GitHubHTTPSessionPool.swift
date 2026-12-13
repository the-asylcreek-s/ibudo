import Foundation
import os

enum GitHubPooledHTTPOutcome: Sendable {
  case redirect(HTTPURLResponse)
  case tooLarge(HTTPURLResponse)
  case complete(HTTPURLResponse, Data)
}

/// One `URLSession` that serves many requests. Redirects are refused and bodies are
/// bounded chunk by chunk as they arrive.
final class GitHubPooledHTTPSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private struct Pending {
    var continuation: CheckedContinuation<GitHubPooledHTTPOutcome, Error>
    var response: HTTPURLResponse?
    var body = Data()
    let limit: Int
    var timedOut = false
  }

  private let pending = OSAllocatedUnfairLock(initialState: [Int: Pending]())
  private var session: URLSession!

  init(configuration: URLSessionConfiguration) {
    super.init()
    session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }

  func invalidate() { session.invalidateAndCancel() }

  /// `deadline` bounds the whole transfer, as `timeoutIntervalForResource` did for a private session.
  func send(
    _ request: URLRequest, responseLimit: Int, deadline: TimeInterval
  ) async throws -> GitHubPooledHTTPOutcome {
    try Task.checkCancellation()
    let task = session.dataTask(with: request)
    let timer = Task { [weak self] in
      try await Task.sleep(for: .seconds(deadline))
      self?.expire(task)
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending.withLock {
          $0[task.taskIdentifier] = Pending(continuation: continuation, limit: responseLimit)
        }
        if Task.isCancelled {
          finish(task, with: .failure(URLError(.cancelled)))
          task.cancel()
        } else {
          task.resume()
        }
      }
    } onCancel: {
      task.cancel()
    }
  }

  private func expire(_ task: URLSessionTask) {
    let known = pending.withLock { pending -> Bool in
      guard pending[task.taskIdentifier] != nil else { return false }
      pending[task.taskIdentifier]?.timedOut = true
      return true
    }
    if known { task.cancel() }
  }

  private func finish(_ task: URLSessionTask, with result: Result<GitHubPooledHTTPOutcome, Error>) {
    let entry = pending.withLock { $0.removeValue(forKey: task.taskIdentifier) }
    entry?.continuation.resume(with: result)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      finish(dataTask, with: .failure(URLError(.badServerResponse)))
      completionHandler(.cancel)
      return
    }
    if (300..<400).contains(http.statusCode) {
      finish(dataTask, with: .success(.redirect(http)))
      completionHandler(.cancel)
      return
    }
    pending.withLock { $0[dataTask.taskIdentifier]?.response = http }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let oversized: HTTPURLResponse? = pending.withLock { pending in
      guard let response = pending[dataTask.taskIdentifier]?.response else {
        return nil
      }
      pending[dataTask.taskIdentifier]?.body.append(data)
      guard let entry = pending[dataTask.taskIdentifier] else {
        return nil
      }
      return entry.body.count > entry.limit ? response : nil
    }
    if let oversized {
      finish(dataTask, with: .success(.tooLarge(oversized)))
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let entry = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else {
      return
    }
    if let error {
      entry.continuation.resume(throwing: entry.timedOut ? URLError(.timedOut) : error)
    } else if let response = entry.response {
      entry.continuation.resume(returning: .complete(response, entry.body))
    } else {
      entry.continuation.resume(throwing: URLError(.badServerResponse))
    }
  }
}

/// Sessions live as long as the workflow scope that owns the pool. Credentials never enter a
/// session, only each request, so sharing one across a scope's requests keeps scopes isolated.
final class GitHubHTTPSessionPool: @unchecked Sendable {
  private struct State {
    var sessions: [GitHubProxyConfiguration?: GitHubPooledHTTPSession] = [:]
    var closed = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// After `close()` the session is private to the caller, which must invalidate it.
  func session(
    for proxy: GitHubProxyConfiguration?, make: () -> GitHubPooledHTTPSession
  ) -> (session: GitHubPooledHTTPSession, pooled: Bool) {
    state.withLockUnchecked { state in
      if state.closed { return (make(), false) }
      if let existing = state.sessions[proxy] { return (existing, true) }
      let created = make()
      state.sessions[proxy] = created
      return (created, true)
    }
  }

  var sessionCount: Int { state.withLock { $0.sessions.count } }

  func close() {
    let sessions = state.withLock { state -> [GitHubPooledHTTPSession] in
      state.closed = true
      defer { state.sessions = [:] }
      return Array(state.sessions.values)
    }
    sessions.forEach { $0.invalidate() }
  }

  deinit { close() }
}
