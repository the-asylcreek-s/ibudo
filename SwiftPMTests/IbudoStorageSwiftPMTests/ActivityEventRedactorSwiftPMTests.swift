import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("ActivityEventRedactor")
struct ActivityEventRedactorSwiftPMTests {
  @Test
  func redactsSecretLikeMetadataKeys() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "test.event",
      severity: .error,
      status: .failed,
      summary: "Failed",
      metadata: [
        "token": .string("secret-token"),
        "api_key": .string("secret-key"),
        "apiKey": .string("secret-key"),
        "private-key": .string("secret-key"),
        "privateKey": .string("secret-key"),
        "path": .string("/Users/asyl/Documents/ibudo"),
      ]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.metadata["token"] == .string("[redacted]"))
    #expect(sanitized.metadata["api_key"] == .string("[redacted]"))
    #expect(sanitized.metadata["apiKey"] == .string("[redacted]"))
    #expect(sanitized.metadata["private-key"] == .string("[redacted]"))
    #expect(sanitized.metadata["privateKey"] == .string("[redacted]"))
    #expect(sanitized.metadata["path"] == .string("/Users/asyl/Documents/ibudo"))
  }

  @Test
  func redactsAuthorizationSubstringsInMetadataStrings() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .github,
      eventType: "gh.command.failed",
      severity: .error,
      status: .failed,
      summary: "GitHub command failed",
      metadata: ["stderr": .string("Authorization: Bearer abc123 failed")]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.metadata["stderr"] == .string("Authorization: [redacted] failed"))
  }

  @Test
  func redactsStandaloneAuthorizationValuesInMetadataAndSummary() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "system.auth",
      severity: .error,
      status: .failed,
      summary: "Bearer secret",
      metadata: ["auth": .string("Basic secret")]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.summary == "[redacted]")
    #expect(sanitized.metadata["auth"] == .string("[redacted]"))
  }

  @Test
  func redactsAuthorizationInSummaryAndMessage() throws {
    let redactor = ActivityEventRedactor()
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "system.auth",
      severity: .error,
      status: .failed,
      summary: "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9",
      message: "Request headers: authorization: Basic dGVzdDpzZWNyZXQ= and more",
      metadata: [:]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.summary == "Authorization: [redacted]")
    #expect(sanitized.message == "Request headers: authorization: [redacted] and more")
  }

  @Test
  func authorizationSanitizationOccursBeforeTruncation() throws {
    let redactor = ActivityEventRedactor(
      limits: ActivityEventRedactionLimits(
        summaryCharacters: 18,
        messageCharacters: 18,
        metadataStringCharacters: 2000,
        metadataJSONBytes: 1024
      )
    )
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "system.auth",
      severity: .error,
      status: .failed,
      summary: "Authorization: Bearer abcdefghijkl",
      message: "Authorization: Basic abcdefghijkl",
      metadata: [:]
    )

    let sanitized = try redactor.sanitize(draft)
    let sanitizedMessage = try #require(sanitized.message)

    #expect(sanitized.summary == "Authorization: [re")
    #expect(sanitizedMessage == "Authorization: [re")
  }

  @Test
  func truncatesSummaryMessageAndMetadataStrings() throws {
    let redactor = ActivityEventRedactor(
      limits: ActivityEventRedactionLimits(
        summaryCharacters: 10,
        messageCharacters: 12,
        metadataStringCharacters: 8,
        metadataJSONBytes: 1024
      )
    )
    let draft = ActivityEventDraft(
      category: .terminal,
      eventType: "terminal.surface.failed",
      severity: .error,
      status: .failed,
      summary: "123456789012345",
      message: "abcdefghijklmnop",
      metadata: ["detail": .string("abcdefghijklmnop")]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.summary == "1234567890")
    #expect(sanitized.message == "abcdefghijkl")
    #expect(sanitized.metadata["detail"] == .string("abcdefgh"))
  }

  @Test
  func negativeLimitsReturnEmptyTruncatedValues() throws {
    let redactor = ActivityEventRedactor(
      limits: ActivityEventRedactionLimits(
        summaryCharacters: -1,
        messageCharacters: -1,
        metadataStringCharacters: -1,
        metadataJSONBytes: 1024
      )
    )
    let draft = ActivityEventDraft(
      category: .system,
      eventType: "test.event",
      severity: .error,
      status: .failed,
      summary: "summary",
      message: "message",
      metadata: ["metadata": .string("metadata")]
    )

    let sanitized = try redactor.sanitize(draft)

    #expect(sanitized.summary == "")
    #expect(sanitized.message == "")
    #expect(sanitized.metadata["metadata"] == .string(""))
  }
  @Test
  func targetContextIsSanitizedBeforePersistence() throws {
    let draft = ActivityEventDraft(category: .ssh, eventType: "ssh.transfer", severity: .info,
      status: .succeeded, summary: "Transferred file", context: .init(
        paneTitle: "password=private", cwd: "/work/ibudo", repoPath: "/work/ibudo",
        hostAlias: "https://user:private@example.test", remoteContext: "token=private"),
      metadata: ["display_name": .string("secret=private"), "source_name": .string("notes.txt")])
    let sanitized = try ActivityEventRedactor().sanitize(draft)
    #expect(!String(reflecting: sanitized).contains("private"))
    #expect(sanitized.context.repoPath == "/work/ibudo")
    #expect(sanitized.context.hostAlias == "https://[redacted]@example.test")
    #expect(sanitized.metadata["source_name"] == .string("notes.txt"))
  }

}
