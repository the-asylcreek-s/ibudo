import CryptoKit
import Foundation
import IbudoDiffRuntime
import Testing

@Suite("Diff renderer scheme handler")
struct DiffRendererSchemeHandlerSwiftPMTests {
  @Test("serves declared resources with manifest MIME and verified bytes")
  func servesDeclaredResource() throws {
    let source = source(path: "assets/app.js", mime: "text/javascript", data: Data("app".utf8))
    let resolver = DiffRendererSchemeRequestResolver(source: source, maximumBodyBytes: 16)

    let response = try resolver.resolve(request("ibudo-diff://bundle/assets/app.js")).get()

    #expect(response.mimeType == "text/javascript")
    #expect(response.body == Data("app".utf8))
    #expect(response.expectedContentLength == 3)
  }

  @Test("refuses unsupported methods, hosts, queries, fragments, and unknown files")
  func rejectsInvalidRequestShapes() throws {
    let resolver = DiffRendererSchemeRequestResolver(source: source())
    let invalid: [(URLRequest, DiffRendererSchemeFailure)] = [
      (request("ibudo-diff://bundle/index.html", method: "POST"), .unsupportedMethod),
      (request("ibudo-diff://other/index.html"), .unknownHost),
      (request("ibudo-diff://user@bundle/index.html"), .credentialsNotAllowed),
      (request("ibudo-diff://user:password@bundle/index.html"), .credentialsNotAllowed),
      (request("ibudo-diff://bundle:123/index.html"), .portNotAllowed),
      (request("ibudo-diff:///index.html"), .unknownHost),
      (request("ibudo-diff://bundle/index.html?asset=other.js"), .queryNotAllowed),
      (request("ibudo-diff://bundle/index.html#content"), .fragmentNotAllowed),
      (request("ibudo-diff://bundle/unknown.js"), .undeclaredResource),
    ]

    for (value, expected) in invalid {
      #expect(try resolver.resolve(value).getError() == expected)
    }
  }

  @Test("accepts URL-standard case equivalence without widening authority")
  func acceptsCanonicalSchemeAndHostCase() throws {
    let resolver = DiffRendererSchemeRequestResolver(source: source())

    let response = try resolver.resolve(request("IBUDO-DIFF://BUNDLE/index.html")).get()

    #expect(response.body == Data("entry".utf8))
  }

  @Test("refuses raw, percent-encoded, and double-encoded traversal")
  func rejectsTraversal() throws {
    let resolver = DiffRendererSchemeRequestResolver(source: source())
    for value in [
      "ibudo-diff://bundle/../index.html",
      "ibudo-diff://bundle/%2e%2e/index.html",
      "ibudo-diff://bundle/%252e%252e/index.html",
      "ibudo-diff://bundle/assets%2f..%2findex.html",
    ] {
      #expect(try resolver.resolve(request(value)).getError() == .invalidPath)
    }
  }

  @Test("refuses mismatched hashes and oversized bodies")
  func rejectsInvalidBodies() throws {
    let bytes = Data("content".utf8)
    let mismatch = DiffRendererSchemeAssetSource(
      entryPath: "index.html",
      protocolVersion: 1,
      buildIdentity: "build",
      resources: [
        DiffRendererSchemeResource(
          path: "index.html",
          sha256: String(repeating: "0", count: 64),
          mimeType: "text/html"
        )
      ],
      load: { _ in bytes }
    )
    #expect(
      try DiffRendererSchemeRequestResolver(source: mismatch).resolve(
        request("ibudo-diff://bundle/index.html")
      ).getError() == .hashMismatch
    )
    #expect(
      try DiffRendererSchemeRequestResolver(
        source: source(data: bytes),
        maximumBodyBytes: bytes.count - 1
      ).resolve(request("ibudo-diff://bundle/index.html")).getError() == .bodyTooLarge
    )
  }

  private func source(
    path: String = "index.html",
    mime: String = "text/html",
    data: Data = Data("entry".utf8)
  ) -> DiffRendererSchemeAssetSource {
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return DiffRendererSchemeAssetSource(
      entryPath: path,
      protocolVersion: 1,
      buildIdentity: "build",
      resources: [DiffRendererSchemeResource(path: path, sha256: hash, mimeType: mime)],
      load: { requestedPath in
        guard requestedPath == path else { throw DiffRendererSchemeFailure.undeclaredResource }
        return data
      }
    )
  }

  private func request(_ value: String, method: String = "GET") -> URLRequest {
    var request = URLRequest(url: URL(string: value)!)
    request.httpMethod = method
    return request
  }
}

private extension Result {
  func getError() throws -> Failure? {
    switch self {
    case .success:
      nil
    case .failure(let error):
      error
    }
  }
}
