import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteFilesSwiftPMTests")
struct SSHRemoteFilesSwiftPMTests {
  @Test
  func requestsConfineCanonicalRemotePathsAndEncodeReadBounds() throws {
    for path in [
      "relative", "~/file", "/root/../file", "/root//file", "/root/./file",
      "/root/", "/root\nfile", "/rooted/file", "/root/\0file",
    ] {
      #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
        try SSHRemoteFilesRequest(method: .stat, root: "/root", path: path)
      }
    }
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/root", path: "/root/日本語 file", offset: 12, maxBytes: 64)
    let object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    #expect(object["method"] as? String == "fs.read")
    #expect(object["max_bytes"] as? Int == 64)
    #expect(object["offset"] as? Int == 12)
    #expect(object["root"] as? String == "/root")
    #expect(throws: Never.self) {
      try SSHRemoteFilesRequest(method: .list, root: "/", path: "/")
    }
    for (offset, count) in [(Int64(-1), 1), (0, 0), (0, 65537), (Int64.max, 1)] {
      #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
        try SSHRemoteFilesRequest(
          method: .read, root: "/", path: "/file", offset: offset, maxBytes: count)
      }
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(method: .read, root: "/", path: "/file")
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(method: .list, root: "/", path: "/", offset: 0)
    }
  }

  @Test
  func decodesTextBinaryAndMetadataWithoutLocalPathInterpretation() throws {
    let request = try readRequest()
    let text = try decode(
      #"{"kind":"file","size":5,"offset":0,"text":"hello","isBinary":false,"hasMore":false}"#,
      request: request)
    #expect(
      text
        == .read(
          .init(
            kind: .file, size: 5, offset: 0, text: "hello", isBinary: false, hasMore: false)))
    let binary = try decode(
      #"{"kind":"file","size":5,"offset":0,"text":null,"isBinary":true,"hasMore":false}"#,
      request: request)
    #expect(
      binary
        == .read(
          .init(
            kind: .file, size: 5, offset: 0, text: nil, isBinary: true, hasMore: false)))
    #expect(
      try decode(
        #"{"kind":"symlink","size":5}"#,
        request: SSHRemoteFilesRequest(method: .stat, root: "/remote", path: "/remote/file"))
        == .stat(.init(kind: .symlink, size: 5)))
  }

  @Test
  func rejectsInvalidReadShapesAndExcessContent() throws {
    for payload in [
      #"{"kind":"file","size":5,"offset":1,"text":"hello","isBinary":false,"hasMore":false}"#,
      #"{"kind":"directory","size":5,"offset":0,"text":"hello","isBinary":false,"hasMore":false}"#,
      #"{"kind":"file","size":-1,"offset":0,"text":"hello","isBinary":false,"hasMore":false}"#,
      #"{"kind":"file","size":5,"offset":0,"text":"hello","isBinary":true,"hasMore":false}"#,
      #"{"kind":"file","size":5,"offset":0,"text":null,"isBinary":false,"hasMore":false}"#,
      #"{"kind":"file","size":5,"offset":0,"text":"","isBinary":false,"hasMore":true}"#,
      #"{"kind":"file","size":5,"offset":0,"text":"hello","isBinary":false,"hasMore":true}"#,
      #"{"kind":"file","size":5,"offset":0,"text":"hello","isBinary":false,"hasMore":false,"path":"private"}"#,
    ] {
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try decode(payload, request: readRequest())
      }
    }
    #expect(throws: SSHRemoteFilesError.protocolFailure) {
      try decode(
        #"{"kind":"file","size":5,"offset":0,"text":"hello","isBinary":false,"hasMore":false}"#,
        request: SSHRemoteFilesRequest(
          method: .read, root: "/remote", path: "/remote/file", offset: 0, maxBytes: 4))
    }
  }

  @Test
  func listingRejectsTraversalDuplicatesAndOversizedArrays() throws {
    let request = try SSHRemoteFilesRequest(method: .list, root: "/remote", path: "/remote")
    for name in ["", ".", "..", "a/b", "line\nbreak"] {
      let payload = try JSONSerialization.data(withJSONObject: [
        "entries": [["name": name, "kind": "file", "size": 1]]
      ])
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(frame: frame(payload), for: request)
      }
    }
    for count in [2, 1025] {
      let payload = try JSONSerialization.data(withJSONObject: [
        "entries": (0..<count).map { _ in ["name": "same", "kind": "file", "size": 1] }
      ])
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(frame: frame(payload), for: request)
      }
    }
    #expect(try decode(#"{"entries":[]}"#, request: request) == .list([]))
  }

  @Test
  func remoteNamesRemainByteExactAcrossUnicodeNormalization() throws {
    let composed = "/caf\u{00e9}"
    let decomposed = "/cafe\u{0301}"
    #expect(composed == decomposed)
    #expect(!SSHRemoteFilesRequest.pathsEqual(composed, decomposed))
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(method: .stat, root: composed, path: decomposed)
    }
    let request = try SSHRemoteFilesRequest(method: .list, root: "/", path: "/")
    let payload = try JSONSerialization.data(withJSONObject: [
      "entries": [
        ["name": "caf\u{00e9}", "kind": "file", "size": 0],
        ["name": "cafe\u{0301}", "kind": "file", "size": 0],
      ]
    ])
    guard
      case .list(let entries) = try SSHRemoteFilesResponse.decode(
        frame: frame(payload), for: request)
    else {
      Issue.record("Expected listing")
      return
    }
    #expect(entries.count == 2)
  }

  @Test
  func rejectsWrongChannelAndOversizedPayload() throws {
    let request = try readRequest()
    let invalidFrames = [
      RemoteCapabilityFrame(
        protocolVersion: 1, channel: .control, requestID: .init(rawValue: "files-1"),
        sequence: 1, messageKind: .response, payload: Data("{}".utf8)),
      frame(Data(repeating: 32, count: SSHRemoteFilesLimits.maximumPayloadBytes + 1)),
    ]
    for value in invalidFrames {
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(frame: value, for: request)
      }
    }
  }

  @Test
  func operationFailuresRemainDistinctFromMalformedProtocol() throws {
    let request = try readRequest()
    for code in SSHRemoteFilesReadError.allCases {
      #expect(throws: SSHRemoteFilesError.readFailure(code)) {
        try SSHRemoteFilesResponse.decode(
          frame: frame(Data("{\"code\":\"\(code.rawValue)\"}".utf8), kind: .error),
          for: request)
      }
    }
    for payload in [
      #"{"code":"unsupported_method"}"#,
      #"{"code":"not_found","message":"private path"}"#,
      #"{"code":"not_found","code":"internal_error"}"#, "garbage",
    ] {
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(
          frame: frame(Data(payload.utf8), kind: .error), for: request)
      }
    }
  }

  private func readRequest() throws -> SSHRemoteFilesRequest {
    try SSHRemoteFilesRequest(
      method: .read, root: "/remote", path: "/remote/file", offset: 0, maxBytes: 64)
  }

  private func decode(_ payload: String, request: SSHRemoteFilesRequest) throws
    -> SSHRemoteFilesResponse
  {
    try SSHRemoteFilesResponse.decode(frame: frame(Data(payload.utf8)), for: request)
  }

  private func frame(_ payload: Data, kind: RemoteCapabilityMessageKind = .response)
    -> RemoteCapabilityFrame
  {
    RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "files-1"),
      sequence: 1, messageKind: kind, payload: payload)
  }
}
