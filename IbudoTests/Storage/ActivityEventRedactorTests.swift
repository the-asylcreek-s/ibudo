import IbudoCore
import XCTest

@testable import IbudoStorage

final class ActivityEventRedactorTests: XCTestCase {
  func testRedactsSecretLikeMetadataKeys() throws {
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

    XCTAssertEqual(sanitized.metadata["token"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["api_key"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["apiKey"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["private-key"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["privateKey"], .string("[redacted]"))
    XCTAssertEqual(sanitized.metadata["path"], .string("/Users/asyl/Documents/ibudo"))
  }

  func testRedactsAuthorizationSubstringsInMetadataStrings() throws {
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

    XCTAssertEqual(sanitized.metadata["stderr"], .string("Authorization: [redacted] failed"))
  }

  func testRedactsStandaloneAuthorizationValuesInMetadataAndSummary() throws {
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

    XCTAssertEqual(sanitized.summary, "[redacted]")
    XCTAssertEqual(sanitized.metadata["auth"], .string("[redacted]"))
  }

  func testRedactsAuthorizationInSummaryAndMessage() throws {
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

    XCTAssertEqual(sanitized.summary, "Authorization: [redacted]")
    XCTAssertEqual(sanitized.message, "Request headers: authorization: [redacted] and more")
  }

  func testAuthorizationSanitizationOccursBeforeTruncation() throws {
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
    let sanitizedMessage = try XCTUnwrap(sanitized.message)

    XCTAssertEqual(sanitized.summary, "Authorization: [re")
    XCTAssertEqual(sanitizedMessage, "Authorization: [re")
  }

  func testTruncatesSummaryMessageAndMetadataStrings() throws {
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

    XCTAssertEqual(sanitized.summary, "1234567890")
    XCTAssertEqual(sanitized.message, "abcdefghijkl")
    XCTAssertEqual(sanitized.metadata["detail"], .string("abcdefgh"))
  }

  func testNegativeLimitsReturnEmptyTruncatedValues() throws {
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

    XCTAssertEqual(sanitized.summary, "")
    XCTAssertEqual(sanitized.message, "")
    XCTAssertEqual(sanitized.metadata["metadata"], .string(""))
  }
}
