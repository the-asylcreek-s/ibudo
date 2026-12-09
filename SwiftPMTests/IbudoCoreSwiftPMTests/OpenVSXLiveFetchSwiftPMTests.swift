import Foundation
@testable import IbudoCore
import Testing

/// Answers `https://open-vsx.org/probe/<id>` from a table keyed by that id, so no test touches the
/// network and tests do not share state beyond the lock-guarded table.
final class OpenVSXStubProtocol: URLProtocol, @unchecked Sendable {
  enum Behaviour {
    case body(Data, status: Int, headers: [String: String])
    case redirect(to: URL)
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var behaviours: [String: Behaviour] = [:]

  static func register(_ behaviour: Behaviour) -> URL {
    let id = UUID().uuidString
    lock.withLock { behaviours[id] = behaviour }
    return url(id)
  }

  static func url(_ id: String) -> URL { URL(string: "https://open-vsx.org/probe/\(id)")! }

  static var configuration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OpenVSXStubProtocol.self]
    return configuration
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url,
      let behaviour = Self.lock.withLock({ Self.behaviours[url.lastPathComponent] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
      return
    }
    switch behaviour {
    case .body(let data, let status, let headers):
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let target):
      let response = HTTPURLResponse(
        url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
    }
  }
}

@Suite("OpenVSXHTTP.fetch")
struct OpenVSXLiveFetchSwiftPMTests {
  private let fetch = OpenVSXHTTP.fetch(configuration: OpenVSXStubProtocol.configuration)

  private func ok(_ data: Data, headers: [String: String] = [:]) -> URL {
    OpenVSXStubProtocol.register(.body(data, status: 200, headers: headers))
  }

  @Test
  func returnsTheBody() async throws {
    let url = ok(Data("hello".utf8))
    #expect(try await fetch(url, 100) == Data("hello".utf8))
  }

  @Test
  func rejectsABodyOverTheCapWhileStreaming() async {
    let url = ok(Data(repeating: 0x61, count: 300 * 1024))
    await #expect(throws: OpenVSXError.tooLarge) { try await fetch(url, 256 * 1024) }
  }

  @Test
  func rejectsADeclaredLengthOverTheCapEarly() async {
    let url = ok(Data("small".utf8), headers: ["Content-Length": "999999"])
    await #expect(throws: OpenVSXError.tooLarge) { try await fetch(url, 256 * 1024) }
  }

  @Test
  func reportsNon2xxStatuses() async {
    let missing = OpenVSXStubProtocol.register(.body(Data(), status: 404, headers: [:]))
    let limited = OpenVSXStubProtocol.register(.body(Data(), status: 429, headers: [:]))
    await #expect(throws: OpenVSXError.badStatus(404)) { try await fetch(missing, 100) }
    await #expect(throws: OpenVSXError.badStatus(429)) { try await fetch(limited, 100) }
  }

  @Test
  func followsARedirectWithinOpenVSX() async throws {
    let target = ok(Data("moved".utf8))
    let url = OpenVSXStubProtocol.register(.redirect(to: target))
    #expect(try await fetch(url, 100) == Data("moved".utf8))
  }

  /// The redirect delegate's policy. A custom `URLProtocol` stub cannot show what a refusal returns.
  @Test(arguments: [
    ("https://open-vsx.org/api/x", true), ("https://OPEN-VSX.org/api/x", true),
    ("https://evil.com/api/x", false), ("http://open-vsx.org/api/x", false),
    ("https://open-vsx.org.evil.com/x", false), ("file:///etc/passwd", false),
    ("https://open-vsx.org:8443/api/x", false),
  ])
  func redirectsStayOnHttpsOpenVSX(target: String, allowed: Bool) {
    #expect(OpenVSXHTTP.allowsRedirect(to: URL(string: target)) == allowed)
  }
}
