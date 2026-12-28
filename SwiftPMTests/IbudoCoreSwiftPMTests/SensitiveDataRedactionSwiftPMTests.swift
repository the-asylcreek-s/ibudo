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

  @Test
  func redactsNotificationAPIKeyValueWithWhitespace() {
    let redaction = SensitiveDataRedaction()

    let sanitized = redaction.sanitizeNotificationText("api key=abc123")

    #expect(sanitized == "api key=[redacted]")
  }

  @Test
  func redactsNotificationSensitiveKeyValuesWithColonSeparators() {
    let redaction = SensitiveDataRedaction()

    #expect(redaction.sanitizeNotificationText("api_key: abc123") == "api_key: [redacted]")
    #expect(redaction.sanitizeNotificationText("token: abc123") == "token: [redacted]")
    #expect(redaction.sanitizeNotificationText("password: abc123") == "password: [redacted]")
  }

  @Test
  func redactsCredentialsInNotificationURLsAndGitHubTokens() {
    let redaction = SensitiveDataRedaction()

    #expect(
      redaction.sanitizeNotificationText("origin\thttps://bob:hunter2@example.com/a.git (fetch)")
        == "origin\thttps://[redacted]@example.com/a.git (fetch)")
    #expect(redaction.sanitizeNotificationText("used ghp_abc123") == "used [redacted]")
    #expect(
      redaction.sanitizeNotificationText("/home/me/sk-learn/a.csv") == "/home/me/sk-learn/a.csv")
  }

  @Test
  func redactsNotificationSensitiveKeyValuesWithCommonPrefixes() {
    let redaction = SensitiveDataRedaction()

    #expect(redaction.sanitizeNotificationText("GITHUB_TOKEN=abc123") == "GITHUB_TOKEN=[redacted]")
    #expect(redaction.sanitizeNotificationText("OPENAI_API_KEY=abc123") == "OPENAI_API_KEY=[redacted]")
  }
}
