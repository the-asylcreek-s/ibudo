import IbudoCore
import XCTest

final class SensitiveDataRedactionTests: XCTestCase {
  func testNormalizesKeyShapesAndDetectsSensitiveKeys() {
    let redaction = SensitiveDataRedaction()

    XCTAssertTrue(redaction.isSensitiveKey("api_key"))
    XCTAssertTrue(redaction.isSensitiveKey("apiKey"))
    XCTAssertTrue(redaction.isSensitiveKey("private-key"))
    XCTAssertTrue(redaction.isSensitiveKey("private key"))
    XCTAssertTrue(redaction.isSensitiveKey("private . key"))
    XCTAssertTrue(redaction.isSensitiveKey("Authorization"))
    XCTAssertFalse(redaction.isSensitiveKey("public_endpoint"))
  }

  func testRedactsAuthorizationHeadersAndStandaloneTokens() {
    let redaction = SensitiveDataRedaction()

    XCTAssertEqual(
      redaction.sanitize("Authorization: Bearer secret-token"), "Authorization: [redacted]")
    XCTAssertEqual(redaction.sanitize("authorization: Basic dGVz"), "authorization: [redacted]")
    XCTAssertEqual(redaction.sanitize("Bearer secret"), "[redacted]")
    XCTAssertEqual(redaction.sanitize("Basic secret"), "[redacted]")
  }

  func testRedactsWithCustomReplacementText() {
    let redaction = SensitiveDataRedaction(replacement: "[REDACTED]")

    XCTAssertEqual(redaction.sanitize("Authorization: Bearer abc"), "Authorization: [REDACTED]")
    XCTAssertEqual(redaction.sanitize("Bearer secret"), "[REDACTED]")
  }
}
