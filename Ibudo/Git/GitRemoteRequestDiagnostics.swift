import Foundation
import IbudoCore
import IbudoDiagnostics

struct GitObservedRemoteTransport: GitRemoteTransporting {
  let transport: any GitRemoteTransporting
  let recorder: RuntimeTraceRecorder

  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    let start = ContinuousClock.now
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "request.method": .string(request.method.rawValue),
      "input.bytes": .number(Double(input.count)),
    ]
    if let id = request.correlationID { attributes["request.id"] = .string(id) }
    let span = recorder.startSpan(name: "git.remote.request", category: .asyncService, attributes: attributes)
    do {
      let result = try await transport.performGit(request, receipt: receipt, input: input, onStart: onStart)
      let elapsed = start.duration(to: .now).components
      let responseAttributes: [String: RuntimeTraceAttributeValue] = [
        "command.start_observed": .bool(result.result.didStart),
        "repository.count": .number(Double(result.result.repositories?.count ?? 0)),
        "stdout.bytes": .number(Double(result.stdout.count)),
        "stderr.bytes": .number(Double(result.stderr.count)),
        "duration.ms": .number(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15),
        "result": .string(result.result.exitCode == 0 ? "succeeded" : "failed"),
      ]
      let combined = attributes.merging(responseAttributes, uniquingKeysWith: { _, value in value })
      recorder.startSpan(name: "git.remote.response", category: .asyncService, attributes: combined).finish()
      span.finish(status: result.result.exitCode == 0 ? .succeeded : .failed)
      return result
    } catch {
      var outcome: [String: RuntimeTraceAttributeValue] = attributes
      if case GitRemoteTransportError.interrupted(let didStart, let dispatched) = error {
        outcome["command.start_observed"] = .bool(didStart)
        outcome["command.possibly_dispatched"] = .bool(dispatched)
      }
      outcome["result"] = .string("unavailable")
      recorder.startSpan(name: "git.remote.response", category: .asyncService, attributes: outcome).finish(status: .failed)
      span.finish(status: .failed)
      throw error
    }
  }
}
