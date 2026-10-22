import Foundation
import IbudoCore
import Testing

@Suite struct GitHubRemoteTransportContractSwiftPMTests {
  @Test func sharedHelperHTTPRequestFixtureRoundTripsWithoutCredentialFields() throws {
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("RemoteHelpers/ibudo-remote/testdata/protocol-v1/github-http.json")
    let data = try Data(contentsOf: fixture)
    let request = try JSONDecoder().decode(GitHubRemoteRequest.self, from: data)
    #expect(request.method == .http)
    #expect(request.context == "opaque")
    #expect(request.inputBytes == 2)
    #expect(request.httpMethod == "POST" && request.semantics == "read")
    let original = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    let encoded = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
    #expect(encoded == original)
    #expect(encoded["environment"] == nil)
    #expect(encoded["token"] == nil)
    #expect(encoded["headers"] == nil)
  }
}
