import Foundation
@testable import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitConflictRemoteAccessSwiftPMTests")
struct GitConflictRemoteAccessSwiftPMTests {
  @Test func captureUsesStreamAndReplaceSendsExpectedBytesOnce() async throws {
    let fixture = try Fixture()
    let transport = ConflictTransport()
    let files = fixture.files(transport)
    let capture = try await files.capture(repositoryID: files.repositoryID, path: "file.txt")
    let replacement = Data("resolved\n".utf8)
    let result = try await files.replace(repositoryID: files.repositoryID, path: "file.txt", expected: capture, data: replacement)
    #expect(result.data == replacement)
    let request = try #require(await transport.requests.last)
    #expect(request.method == .replace)
    #expect(request.path == "file.txt")
    #expect(request.stdoutLimit == 16 * 1024 * 1024)
    let sent = try JSONDecoder().decode(GitConflictWriteRequest.self, from: await transport.input)
    #expect(sent.expected == capture)
    #expect(sent.data == replacement)
    #expect(await transport.requests.count == 2)
  }

  @Test func interruptedDispatchedMutationIsUncertainAndNeverReplayed() async throws {
    let fixture = try Fixture()
    let transport = ConflictTransport(error: .interrupted(didStart: false, dispatched: true))
    let files = fixture.files(transport)
    await #expect(throws: GitConflictServiceError.outcomeUncertain) {
      try await files.replace(repositoryID: files.repositoryID, path: "file.txt",
        expected: ConflictTransport.capture, data: Data("resolved".utf8))
    }
    #expect(await transport.requests.count == 1)
  }

  @Test func mismatchedAcknowledgementIsUncertain() async throws {
    let fixture = try Fixture()
    let transport = ConflictTransport(mismatch: true)
    let files = fixture.files(transport)
    await #expect(throws: GitConflictServiceError.outcomeUncertain) {
      try await files.replace(repositoryID: files.repositoryID, path: "file.txt",
        expected: ConflictTransport.capture, data: Data("resolved".utf8))
    }
  }

  @Test func contextChangeRefusesRemoteDispatch() async throws {
    let fixture = try Fixture()
    let transport = ConflictTransport()
    let files = fixture.files(transport)
    await #expect(throws: GitConflictServiceError.contextChanged) {
      try await files.replace(repositoryID: files.repositoryID, path: "file.txt",
        expected: ConflictTransport.capture, data: Data("resolved".utf8), contextMatches: { false })
    }
    #expect(await transport.requests.isEmpty)
  }

  @Test func serverStaleAndUnsupportedAreDefiniteFailures() async throws {
    let fixture = try Fixture()
    for code in ["conflict_stale", "conflict_unsupported"] {
      let transport = ConflictTransport(code: code)
      let files = fixture.files(transport)
      do {
        _ = try await files.replace(repositoryID: files.repositoryID, path: "file.txt",
          expected: ConflictTransport.capture, data: Data())
        Issue.record("Expected a refusal")
      } catch let error as GitConflictServiceError {
        #expect(error != .outcomeUncertain)
        if code == "conflict_stale" { #expect(error == .staleSnapshot) }
      }
      #expect(await transport.requests.count == 1)
    }
  }

  private struct Fixture {
    let receipt: GitRemoteExecutionReceipt
    init() throws {
      let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
        .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
      let endpoint = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
      let target = TerminalContextTarget(locality: .remote, paneContentID: "conflict-test", cwdSource: .sshRemote,
        path: "/project", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "session",
        remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
      receipt = try #require(GitRemoteExecutionReceipt(endpoint: endpoint, terminalTarget: target))
    }
    func files(_ transport: any GitRemoteTransporting) -> GitRemoteRepositoryFiles {
      GitRemoteRepositoryFiles(receipt: receipt, binding: .init(root: "/project", token: "verified"), transport: transport)
    }
  }
}

private actor ConflictTransport: GitRemoteTransporting {
  static let capture = GitConflictFileCapture(data: Data("file\n".utf8), fileIdentity: Data("inode".utf8),
    indexState: Data("index".utf8), operationIdentity: Data("merge".utf8), markerWidth: 7)
  let error: GitRemoteTransportError?
  let code: String?
  let mismatch: Bool
  private(set) var requests: [GitRemoteRequest] = []
  private(set) var input = Data()
  init(error: GitRemoteTransportError? = nil, code: String? = nil, mismatch: Bool = false) {
    self.error = error; self.code = code; self.mismatch = mismatch
  }
  func performGit(_ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void) async throws -> GitRemoteResponse {
    requests.append(request)
    self.input = input
    if let error { throw error }
    var payload: [String: Any] = ["exitCode": code == nil ? 0 : 1, "didStart": true,
      "timedOut": false, "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false]
    if let code { payload["code"] = code }
    let result = try JSONDecoder().decode(GitRemoteResult.self, from: JSONSerialization.data(withJSONObject: payload))
    var capture = Self.capture
    if request.method == .replace, !mismatch {
      let payload = try JSONDecoder().decode(GitConflictWriteRequest.self, from: input)
      capture = GitConflictFileCapture(data: payload.data ?? Data(), fileIdentity: capture.fileIdentity,
        indexState: capture.indexState, operationIdentity: capture.operationIdentity, markerWidth: capture.markerWidth)
    }
    return GitRemoteResponse(result: result, stdout: try JSONEncoder().encode(capture))
  }
}
