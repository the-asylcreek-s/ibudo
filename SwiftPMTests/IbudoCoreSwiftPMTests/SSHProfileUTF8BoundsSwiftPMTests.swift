import Foundation
import IbudoCore
import Testing

@Suite("SSHProfile UTF-8 bounds")
struct SSHProfileUTF8BoundsSwiftPMTests {
  private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func parentScalarAcceptsBoundaryAndRejectsOversizedCombiningCluster() throws {
    let boundary = combiningValue(byteCount: SSHProfileLimits.maxDisplayNameUTF8ByteCount)
    let oversized = boundary + "\u{0301}"

    let profile = try SSHProfile(
      displayName: boundary,
      address: "host.example",
      createdAt: timestamp,
      updatedAt: timestamp)

    #expect(profile.displayName == boundary)
    #expect(throws: SSHProfileValidationError.emptyDisplayName) {
      _ = try SSHProfile(
        displayName: oversized,
        address: "host.example",
        createdAt: timestamp,
        updatedAt: timestamp)
    }
  }

  @Test
  func childValuesAcceptBoundariesAndRejectOversizedCombiningClusters() throws {
    let identityBoundary = combiningValue(
      byteCount: SSHProfileLimits.maxIdentityPathUTF8ByteCount)
    let tagBoundary = combiningValue(byteCount: SSHProfileLimits.maxTagUTF8ByteCount)
    let environmentBoundary = combiningValue(
      byteCount: SSHProfileLimits.maxEnvironmentValueUTF8ByteCount)
    let commandBoundary = combiningValue(
      byteCount: SSHProfileLimits.maxLocalCommandUTF8ByteCount)

    _ = try SSHIdentityFileReference(path: identityBoundary)
    _ = try SSHEnvironmentAssignment(name: "VALUE", value: environmentBoundary)
    _ = try SSHProfileOptions(permitLocalCommand: .yes, localCommand: commandBoundary)
    _ = try SSHProfile(
      displayName: "host",
      address: "host.example",
      tags: [tagBoundary],
      createdAt: timestamp,
      updatedAt: timestamp)

    #expect(throws: SSHProfileValidationError.invalidIdentityFilePath) {
      _ = try SSHIdentityFileReference(path: identityBoundary + "\u{0301}")
    }
    #expect(throws: SSHProfileValidationError.invalidEnvironmentAssignment) {
      _ = try SSHEnvironmentAssignment(name: "VALUE", value: environmentBoundary + "\u{0301}")
    }
    #expect(throws: SSHProfileValidationError.invalidLocalCommandPolicy) {
      _ = try SSHProfileOptions(
        permitLocalCommand: .yes, localCommand: commandBoundary + "\u{0301}")
    }
    #expect(throws: SSHProfileValidationError.valueTooLong) {
      _ = try SSHProfile(
        displayName: "host",
        address: "host.example",
        tags: [tagBoundary + "\u{0301}"],
        createdAt: timestamp,
        updatedAt: timestamp)
    }
  }

  @Test
  func provenanceAcceptsBoundaryAndRejectsOversizedCombiningCluster() throws {
    let sourceBoundary = combiningValue(
      byteCount: SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount)
    let selectorBoundary = combiningValue(
      byteCount: SSHSourceProvenanceLimits.maxHostSelectorUTF8ByteCount)

    _ = try SSHProfileSourceProvenance(
      sourceID: sourceBoundary,
      hostSelector: selectorBoundary,
      declaration: SSHSourceSpan(sourceID: sourceBoundary, startLine: 1, endLine: 1),
      importerVersion: 1)

    #expect(throws: SSHProfileValidationError.invalidSourceIdentity) {
      _ = try SSHSourceSpan(
        sourceID: sourceBoundary + "\u{0301}", startLine: 1, endLine: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      _ = try SSHProfileSourceProvenance(
        sourceID: sourceBoundary,
        hostSelector: selectorBoundary + "\u{0301}",
        declaration: SSHSourceSpan(sourceID: sourceBoundary, startLine: 1, endLine: 1),
        importerVersion: 1)
    }
  }

  private func combiningValue(byteCount: Int) -> String {
    precondition(byteCount >= 3 && byteCount.isMultiple(of: 2))
    return "a" + "e" + String(repeating: "\u{0301}", count: (byteCount - 2) / 2)
  }
}
