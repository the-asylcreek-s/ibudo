import Foundation
import IbudoCore
import IbudoTerminalRuntime

struct SSHRemoteCapabilityRecordingExecutor: SSHRemoteHelperProcessExecuting {
  let underlying: any SSHRemoteHelperProcessExecuting
  let evidence: SSHRemoteCapabilityProcessEvidence
  let tamperHello: SSHRemoteCapabilityHelloTamper?
  let forceProbeIncompatible: Bool

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    let output = try await underlying.run(request)
    if let processID = output.processID, let processGroupID = output.processGroupID {
      evidence.record(role: request.role, processID: processID, processGroupID: processGroupID)
    }
    if request.role == .probe, forceProbeIncompatible {
      let incompatible = Data(
        #"{"helperName":"ibudo-remote","helperVersion":"9.9.9","protocolVersion":1,"platform":"darwin-arm64","buildDigest":"0000000000000000000000000000000000000000000000000000000000000000","capabilities":["control","filesystem.transport","remote_tool.ingress"]}"#
          .utf8)
      return SSHRemoteHelperProcessOutput(
        stdout: incompatible,
        processID: output.processID,
        processGroupID: output.processGroupID)
    }
    return output
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    let handle = try await underlying.start(request)
    evidence.record(
      role: request.role,
      processID: handle.processID,
      processGroupID: handle.processGroupID
    )
    return SSHRemoteCapabilityRecordingHandle(
      underlying: handle,
      evidence: evidence,
      tamperHello: request.role == .primary ? tamperHello : nil)
  }
}

private final class SSHRemoteCapabilityRecordingHandle: SSHRemoteHelperStreamingHandle,
  @unchecked Sendable
{
  let underlying: any SSHRemoteHelperStreamingHandle
  let evidence: SSHRemoteCapabilityProcessEvidence
  let tamperHello: SSHRemoteCapabilityHelloTamper?
  private let lock = NSLock()
  private var didTamper = false
  var role: SSHCapabilityProcessRole { underlying.role }
  var processID: pid_t { underlying.processID }
  var processGroupID: pid_t { underlying.processGroupID }
  init(
    underlying: any SSHRemoteHelperStreamingHandle,
    evidence: SSHRemoteCapabilityProcessEvidence,
    tamperHello: SSHRemoteCapabilityHelloTamper?
  ) {
    self.underlying = underlying
    self.evidence = evidence
    self.tamperHello = tamperHello
  }
  func write(_ data: Data) async throws {
    evidence.recordWrite(role: role, data: data)
    await evidence.beforeWrite(role: role)
    try await underlying.write(data)
  }
  func read(maxBytes: Int) async throws -> Data? {
    guard let data = try await underlying.read(maxBytes: maxBytes) else { return nil }
    guard let tamperHello else { return data }
    let shouldTamper = lock.withLock { () -> Bool in
      guard !didTamper else { return false }
      didTamper = true
      return true
    }
    guard shouldTamper,
      let newline = data.firstIndex(of: 0x0A),
      var object = try JSONSerialization.jsonObject(with: data[..<newline]) as? [String: Any]
    else { return data }
    switch tamperHello {
    case .version: object["negotiatedProtocolVersion"] = 2
    case .digest: object["buildDigest"] = String(repeating: "0", count: 64)
    case .hmac: object["challengeResponse"] = Data(repeating: 0, count: 32).base64EncodedString()
    }
    var mutated = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    mutated.append(0x0A)
    mutated.append(data[data.index(after: newline)...])
    return mutated
  }
  func acceptHandshake() async -> Bool { await underlying.acceptHandshake() }
  func closeStdin() async { await underlying.closeStdin() }
  func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool {
    await underlying.waitUntilExit(before: deadline)
  }
  func cancel() { underlying.cancel() }
  func wait() async -> SSHCapabilityProcessResult { await underlying.wait() }
}
