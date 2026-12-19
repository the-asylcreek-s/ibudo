import Foundation
import Testing

@testable import IbudoCore

@Suite("GitHubCheckPolicy")
struct GitHubCheckPolicySwiftPMTests {
  @Test(arguments: [
    ([], GitHubCheckOverallStatus.noChecks),
    (["pass"], .passing),
    (["skipping", "pass"], .skipping),
    (["cancel", "pass", "skipping"], .cancelled),
    (["future", "cancel", "pass"], .unknown),
    (["pending", "future", "cancel", "pass"], .pending),
    (["fail", "pending", "future", "cancel", "pass"], .failing),
  ])
  func overallStatusUsesConservativePrecedence(
    buckets: [String], expected: GitHubCheckOverallStatus
  ) throws {
    #expect(try GitHubCheckSummary(wireBuckets: buckets).overallStatus == expected)
  }

  @Test
  func wireBucketsHaveExactCountsAndUnknownValuesNeverPass() throws {
    let summary = try GitHubCheckSummary(wireBuckets: [
      "pass", "pass", "fail", "pending", "skipping", "cancel", "cancelled", "neutral",
    ])

    #expect(summary.counts.pass == 2)
    #expect(summary.counts.fail == 1)
    #expect(summary.counts.pending == 1)
    #expect(summary.counts.skipping == 1)
    #expect(summary.counts.cancelled == 1)
    #expect(summary.counts.unknown == 2)
    #expect(summary.overallStatus == .failing)
  }

  @Test
  func explicitMixedUnknownAndNoChecksRemainDistinct() throws {
    #expect(try GitHubCheckSummary(wireBuckets: []).overallStatus == .noChecks)
    #expect(try GitHubCheckSummary(wireBuckets: ["new_value"]).overallStatus == .unknown)
  }

  @Test
  func hasPendingIsTrueWhenAnyCheckIsPendingEvenIfAnotherFails() throws {
    #expect(try GitHubCheckSummary(wireBuckets: ["fail", "pending"]).hasPending)
    #expect(try GitHubCheckSummary(wireBuckets: ["fail", "pending"]).overallStatus == .failing)
    #expect(try !GitHubCheckSummary(wireBuckets: ["pass", "fail"]).hasPending)
    #expect(try !GitHubCheckSummary(wireBuckets: []).hasPending)
  }

  @Test
  func decodedCountsRejectNegativeAndUnboundedValuesWithoutOverflowing() {
    let negative = Data(
      #"{"pass":-1,"fail":0,"pending":0,"skipping":0,"cancelled":0,"unknown":0}"#.utf8)
    let unbounded = Data(
      #"{"pass":9223372036854775807,"fail":9223372036854775807,"pending":0,"skipping":0,"cancelled":0,"unknown":0}"#
        .utf8)

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubCheckCounts.self, from: negative)
    }
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubCheckCounts.self, from: unbounded)
    }
  }
}
