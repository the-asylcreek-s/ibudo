import IbudoCore
import Testing

@Suite("SensitiveDataRedactionSwiftPMTests")
struct SensitiveDataRedactionSwiftPMTests {
  @Test
  func normalizesKeyShapesAndDetectsSensitiveKeys() {
    let redaction = SensitiveDataRedaction()

    #expect(redaction.isSensitiveKey("api_key"))
    #expect(redaction.isSensitiveKey("apiKey"))
    #expect(redaction.isSensitiveKey("private-key"))
    #expect(redaction.isSensitiveKey("private key"))
    #expect(redaction.isSensitiveKey("private . key"))
    #expect(redaction.isSensitiveKey("Authorization"))
    #expect(!redaction.isSensitiveKey("public_endpoint"))
  }

  @Test
  func redactsAuthorizationHeadersAndStandaloneTokens() {
    let redaction = SensitiveDataRedaction()

    #expect(redaction.sanitize("Authorization: Bearer secret-token") == "Authorization: [redacted]")
    #expect(redaction.sanitize("authorization: Basic dGVz") == "authorization: [redacted]")
    #expect(redaction.sanitize("Bearer secret") == "[redacted]")
    #expect(redaction.sanitize("Basic secret") == "[redacted]")
  }

  @Test
  func redactsWithCustomReplacementText() {
    let redaction = SensitiveDataRedaction(replacement: "[REDACTED]")

    #expect(redaction.sanitize("Authorization: Bearer abc") == "Authorization: [REDACTED]")
    #expect(redaction.sanitize("Bearer secret") == "[REDACTED]")
  }
}
