import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHManagedCopyEndpointTests {
  @Test(arguments: [false, true])
  func sendsFolderFieldsOnlyToAnOwnerWithFolderSupport(supportsFolders: Bool) async throws {
    let requests = SentRequests()
    let target = endpoint(owner: "a", supportsFolders: supportsFolders, requests: requests)
    let sameOwner = try await target.captureCopyFile(path: "/src/run.sh")
    let otherOwner = try await endpoint(
      owner: "b", supportsFolders: supportsFolders, requests: requests
    ).captureCopyFile(path: "/src/run.sh")
    let sent = supportsFolders ? true : nil
    #expect(await requests.payload("fs.read")?["executable"] as? Bool == sent)

    for file in [sameOwner, otherOwner] {
      await #expect(throws: (any Error).self) {
        try await target.copy(file, to: "/dest", quiet: true)
      }
    }
    let copy = try #require(await requests.payload("ssh.copy.begin"))
    #expect(copy["quiet"] as? Bool == sent)
    #expect(copy["executable"] == nil)
    // Another owner's file is relayed as an upload, which has to say it is executable.
    let upload = try #require(await requests.payload("ssh.upload.begin"))
    #expect(upload["quiet"] as? Bool == sent)
    #expect(upload["executable"] as? Bool == sent)

    let before = await requests.count
    await #expect(
      throws: supportsFolders
        ? SSHFileUploadError.folderExists : SSHFileUploadError.destinationUnavailable
    ) { try await target.createFolder("/dest/new") }
    #expect(await requests.count == before + (supportsFolders ? 1 : 0))
    let made = await requests.payload("fs.mkdir")?["path"] as? String
    #expect(made == (supportsFolders ? "/dest/new" : nil))
  }

  private func endpoint(
    owner: String, supportsFolders: Bool = false, requests: SentRequests
  ) -> SSHManagedCopyEndpoint {
    SSHManagedCopyEndpoint(
      paneID: PaneContentID(rawValue: owner), label: owner,
      resource: ServerSSHConnectionResource(
        owner: .init(serverID: owner, epoch: "epoch"), connectionID: owner,
        generation: "generation", terminalID: owner, profileID: owner, profileRevision: 1),
      sessionID: "helper", supportsFolders: supportsFolders, isCurrent: { true },
      filesRequest: { try await requests.files($0) },
      transferRequest: { method, data, _ in try await requests.transfer(method, data) })
  }
}

/// Answers reads that ask with an executable file, and `mkdir` with `exists`; transfers are only recorded.
private actor SentRequests {
  private var sent: [(method: String, data: Data)] = []
  var count: Int { sent.count }

  func payload(_ method: String) -> sending [String: Any]? {
    sent.last { $0.method == method }
      .flatMap { try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any] }
  }

  func files(_ data: Data) throws -> RemoteCapabilityFrame {
    let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let method = try #require(request["method"] as? String)
    sent.append((method, data))
    var reply: [String: Any] =
      method == "fs.mkdir"
      ? ["code": "exists"]
      : [
        "kind": "file", "size": 1, "offset": 0, "encoding": "base64", "data": "IQ==",
        "revision": String(repeating: "a", count: 64), "hasMore": false,
      ]
    reply["executable"] = request["executable"]
    return RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "files"),
      sequence: 1, messageKind: method == "fs.mkdir" ? .error : .response,
      payload: try JSONSerialization.data(withJSONObject: reply))
  }

  func transfer(_ method: String, _ data: Data) throws -> Data {
    sent.append((method, data))
    throw SSHFileUploadError.protocolFailure
  }
}
