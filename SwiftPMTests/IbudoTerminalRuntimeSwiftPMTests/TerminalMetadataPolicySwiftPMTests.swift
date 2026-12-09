import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("Terminal metadata policy")
struct TerminalMetadataPolicySwiftPMTests {
  @Test func cwdPolicyAcceptsExistingAbsoluteLocalDirectory() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let policy = TerminalMetadataPolicy(fileManager: .default)

    let decision = policy.acceptWorkingDirectory(directory.path)

    #expect(decision == .accepted(directory.path))
  }

  @Test func cwdPolicyRejectsEmptyRelativeRemoteMissingAndFilePaths() throws {
    let file = try makeFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let policy = TerminalMetadataPolicy(fileManager: .default)

    #expect(policy.acceptWorkingDirectory(" ") == .ignored(reason: "empty"))
    #expect(policy.acceptWorkingDirectory("src") == .ignored(reason: "relative"))
    #expect(policy.acceptWorkingDirectory("ssh://host/repo") == .ignored(reason: "remote"))
    #expect(policy.acceptWorkingDirectory("ssh:host/repo") == .ignored(reason: "remote"))
    #expect(policy.acceptWorkingDirectory("/path/that/does/not/exist") == .ignored(reason: "missing"))
    #expect(policy.acceptWorkingDirectory(file.path) == .ignored(reason: "not_directory"))
  }

  @Test func progressPolicyNormalizesPercent() {
    let policy = TerminalMetadataPolicy(fileManager: .default)

    #expect(policy.normalizeProgress(state: .set, percent: 140).percent == 100)
    #expect(policy.normalizeProgress(state: .set, percent: -5).percent == 0)
    #expect(policy.normalizeProgress(state: .indeterminate, percent: 50).percent == nil)
    #expect(policy.normalizeProgress(state: .none, percent: 50).percent == nil)
    #expect(policy.normalizeProgress(state: .paused, percent: 50).percent == 50)
    #expect(policy.normalizeProgress(state: .error, percent: 50).percent == 50)
    #expect(policy.normalizeProgress(state: .error, percent: nil).percent == nil)
  }

  @Test func notificationPolicyRedactsAndBoundsText() {
    let policy = TerminalMetadataPolicy(fileManager: .default)
    let raw = "api key=abc123 " + String(repeating: "x", count: 240)

    let sanitized = policy.sanitizeNotificationText(raw)

    #expect(!sanitized.contains("abc123"))
    #expect(sanitized.contains("[redacted]"))
    #expect(sanitized.count <= TerminalNotificationMetadata.maxSummaryCharacters)
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeFile() throws -> URL {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-\(UUID().uuidString)", isDirectory: false)
    try Data().write(to: file)
    return file
  }
}
