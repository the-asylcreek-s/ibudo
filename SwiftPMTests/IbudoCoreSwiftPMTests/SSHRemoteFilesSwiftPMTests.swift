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
    for count in [2, SSHRemoteFilesLimits.maximumEntries + 1] {
      let payload = try JSONSerialization.data(withJSONObject: [
        "entries": (0..<count).map { _ in ["name": "same", "kind": "file", "size": 1] }
      ])
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(frame: frame(payload), for: request)
      }
    }
    #expect(try decode(#"{"entries":[]}"#, request: request) == .list([]))
    #expect(
      try decode(#"{"entries":[],"omitted":["Icon\r"]}"#, request: request)
        == .list([], omitted: ["Icon\r"]))
  }

  @Test
  func listingCarriesModifiedDatesAndTruncation() throws {
    let request = try SSHRemoteFilesRequest(method: .list, root: "/remote", path: "/remote")
    let entries = #"[{"name":"a","kind":"file","size":1,"modified":12.5}]"#
    #expect(
      try decode(#"{"entries":\#(entries),"truncated":false,"total":1}"#, request: request)
        == .list([.init(name: "a", kind: .file, size: 1, modified: 12.5)]))
    #expect(
      try decode(#"{"entries":\#(entries),"truncated":true,"total":5000}"#, request: request)
        == .truncatedList([.init(name: "a", kind: .file, size: 1, modified: 12.5)], total: 5000))
    #expect(throws: SSHRemoteFilesError.protocolFailure) {
      try decode(#"{"entries":\#(entries),"truncated":true,"total":0}"#, request: request)
    }
    #expect(throws: SSHRemoteFilesError.protocolFailure) {
      try decode(#"{"entries":\#(entries),"truncated":true}"#, request: request)
    }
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
      case .list(let entries, _) = try SSHRemoteFilesResponse.decode(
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

  @Test
  func resolveRequestsMayNameAPathOutsideTheirSessionRoot() throws {
    let request = try SSHRemoteFilesRequest(method: .resolve, root: "/work", path: "/etc/alternatives/editor")
    let object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    #expect(object["method"] as? String == "fs.resolve")
    #expect(object["root"] as? String == "/work")
    #expect(object["path"] as? String == "/etc/alternatives/editor")
    // Only resolve skips containment, and the path still has to be canonical.
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(method: .stat, root: "/work", path: "/etc/hosts")
    }
    for path in ["relative", "/a/../b", "/a//b"] {
      #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
        try SSHRemoteFilesRequest(method: .resolve, root: "/work", path: path)
      }
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(method: .resolve, root: "/work", path: "/x", offset: 0)
    }
  }

  @Test
  func decodesResolveAndRefusesMalformedOrOldHelperAnswers() throws {
    let request = try SSHRemoteFilesRequest(method: .resolve, root: "/work", path: "/work/link")
    #expect(
      try decode(#"{"path":"/srv/target.txt","kind":"file"}"#, request: request)
        == .resolve(path: "/srv/target.txt", kind: .file))
    #expect(
      try decode(#"{"path":"/srv","kind":"directory"}"#, request: request)
        == .resolve(path: "/srv", kind: .directory))
    for payload in [
      #"{"path":"/srv/t","kind":"symlink"}"#, #"{"path":"relative","kind":"file"}"#,
      #"{"path":"/a/../b","kind":"file"}"#, #"{"path":"/srv/t"}"#,
      #"{"path":"/srv/t","kind":"file","size":1}"#,
    ] {
      #expect(throws: SSHRemoteFilesError.protocolFailure) { try decode(payload, request: request) }
    }
    // An older helper answers an unknown method with this code.
    #expect(throws: SSHRemoteFilesError.unavailable) {
      try SSHRemoteFilesResponse.decode(
        frame: frame(Data(#"{"code":"unsupported_method"}"#.utf8), kind: .error), for: request)
    }
  }

  @Test func byteReadRequestsRequireBoundedEncodingAndFollowupRevision() throws {
    let revision = String(repeating: "a", count: 64)
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/remote", path: "/remote/file", offset: 65_536,
      maxBytes: 65_536, encoding: .base64, expectedRevision: revision)
    let object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    #expect(object["encoding"] as? String == "base64")
    #expect(object["expected_revision"] as? String == revision)
    for invalid in ["", "abc", String(repeating: "A", count: 64), String(repeating: "a", count: 65)] {
      #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
        try SSHRemoteFilesRequest(
          method: .read, root: "/remote", path: "/remote/file", offset: 1, maxBytes: 1,
          encoding: .base64, expectedRevision: invalid)
      }
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(
        method: .read, root: "/remote", path: "/remote/file", offset: 1, maxBytes: 1,
        encoding: .base64)
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(
        method: .stat, root: "/remote", path: "/remote/file", encoding: .base64)
    }
    #expect(throws: SSHRemoteFilesError.readFailure(.invalidPath)) {
      try SSHRemoteFilesRequest(
        method: .read, root: "/remote", path: "/remote/file", offset: 0, maxBytes: 1,
        expectedRevision: revision)
    }
  }

  @Test func byteReadsPreserveArbitraryBytesAndUTF8Fragments() throws {
    for data in [Data([0, 255, 0xe4]), Data(), Data(repeating: 255, count: 65_536)] {
      let payload = byteReadObject(data: data, size: Int64(data.count))
      let request = try SSHRemoteFilesRequest(
        method: .read, root: "/remote", path: "/remote/file", offset: 0,
        maxBytes: 65_536, encoding: .base64)
      let response = try SSHRemoteFilesResponse.decode(
        frame: frame(JSONSerialization.data(withJSONObject: payload)), for: request)
      guard case .read(let read) = response else { Issue.record("Expected read"); continue }
      #expect(read.data == data)
      #expect(read.text == nil)
      #expect(read.revision == String(repeating: "a", count: 64))
    }
    let split = byteReadObject(data: Data([0xe4]), size: 3, hasMore: true)
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/remote", path: "/remote/file", offset: 0,
      maxBytes: 1, encoding: .base64)
    guard case .read(let read) = try SSHRemoteFilesResponse.decode(
      frame: frame(JSONSerialization.data(withJSONObject: split)), for: request)
    else { Issue.record("Expected fragment"); return }
    #expect(read.data == Data([0xe4]))
  }

  @Test func byteReadsReportExecutableOnlyWhenTheOwnerSaysSo() throws {
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/remote", path: "/remote/file", offset: 0,
      maxBytes: 2, encoding: .base64)
    var object = byteReadObject(data: Data([1]), size: 1)
    for executable in [nil, true] as [Bool?] {
      object["executable"] = executable
      guard case .read(let read) = try SSHRemoteFilesResponse.decode(
        frame: frame(JSONSerialization.data(withJSONObject: object)), for: request)
      else { Issue.record("Expected read"); continue }
      #expect(read.isExecutable == (executable ?? false))
    }
    object["executable"] = "yes"
    #expect(throws: SSHRemoteFilesError.protocolFailure) {
      try SSHRemoteFilesResponse.decode(
        frame: frame(JSONSerialization.data(withJSONObject: object)), for: request)
    }
  }

  @Test func mkdirAnswersLikeStatAndAnOldHelperIsUnavailable() throws {
    let request = try SSHRemoteFilesRequest(method: .mkdir, root: "/", path: "/srv/new")
    #expect(
      try decode(#"{"kind":"directory","size":64}"#, request: request)
        == .stat(.init(kind: .directory, size: 64)))
    for (code, error) in [
      ("exists", SSHRemoteFilesError.readFailure(.exists)), ("unsupported_method", .unavailable),
    ] {
      #expect(throws: error) {
        try SSHRemoteFilesResponse.decode(
          frame: frame(Data(#"{"code":"\#(code)"}"#.utf8), kind: .error), for: request)
      }
    }
  }

  @Test func byteReadResponseRejectsInvalidShapeBoundsAndRevision() throws {
    let request = try SSHRemoteFilesRequest(
      method: .read, root: "/remote", path: "/remote/file", offset: 0,
      maxBytes: 2, encoding: .base64, expectedRevision: String(repeating: "a", count: 64))
    let valid = byteReadObject(data: Data([0, 255]), size: 2)
    for (key, value) in [
      ("data", "%%%" as Any), ("data", ""), ("data", "AAAA"), ("data", "AP9="),
      ("size", -1), ("offset", 1), ("hasMore", true), ("encoding", "hex"),
      ("kind", "symlink"), ("revision", "bad"), ("text", "unexpected"),
    ] {
      var object = valid
      object[key] = value
      #expect(throws: SSHRemoteFilesError.protocolFailure) {
        try SSHRemoteFilesResponse.decode(
          frame: frame(JSONSerialization.data(withJSONObject: object)), for: request)
      }
    }
    var changed = valid
    changed["revision"] = String(repeating: "b", count: 64)
    #expect(throws: SSHRemoteFilesError.readFailure(.fileChanged)) {
      try SSHRemoteFilesResponse.decode(
        frame: frame(JSONSerialization.data(withJSONObject: changed)), for: request)
    }
    #expect(throws: SSHRemoteFilesError.protocolFailure) {
      try decode(
        #"{"kind":"file","size":2,"offset":0,"text":"ab","isBinary":false,"hasMore":false}"#,
        request: request)
    }
  }

  private func byteReadObject(
    data: Data, size: Int64, hasMore: Bool = false
  ) -> [String: Any] {
    ["kind": "file", "size": size, "offset": 0, "encoding": "base64",
      "data": data.base64EncodedString(), "revision": String(repeating: "a", count: 64),
      "hasMore": hasMore]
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
