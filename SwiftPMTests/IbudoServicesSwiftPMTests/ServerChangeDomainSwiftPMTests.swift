import Foundation
@testable import IbudoServices
import Testing

struct ServerChangeDomainSwiftPMTests {
  @Test
  func terminalPolicyEncodesAsTheServersDomainName() throws {
    let data = try JSONEncoder().encode([ServerChangeDomain.terminalPolicy])
    #expect(String(decoding: data, as: UTF8.self) == #"["terminalPolicy"]"#)
  }
}
