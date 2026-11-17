import Foundation
import IbudoCore
import Testing

struct ActivityHistoryContextSwiftPMTests {
  @Test func everyCategoryAndOutcomeKeepsRecognizableTargets() {
    for category in ActivityEventCategory.allCases {
      for status in ActivityEventStatus.allCases {
        let entry = ActivityHistoryEntry(record: .init(draft: .init(
          category: category, eventType: "test", severity: .info, status: status,
          summary: "An operation", context: .init(
            paneTitle: "Build", cwd: "/work/ibudo/Sources", repoPath: "/work/ibudo", hostAlias: "mini"))))
        #expect(entry.context.summary == "mini · Build · ibudo")
        #expect(entry.context.details.map(\.label) == ["Host", "Terminal", "Repository", "Directory"])
        #expect(entry.context.details.first(where: { $0.label == "Repository" })?.value == "/work/ibudo")
      }
    }
  }

  @Test func contextRedactsSecretsBoundsTextAndNeverProjectsArbitraryMetadata() {
    let context = ActivityHistoryContext(draft: .init(
      category: .ssh, eventType: "ssh.transfer", severity: .info, status: .succeeded,
      summary: "Transferred file", context: .init(
        paneTitle: "Build\npassword=secret", cwd: String(repeating: "x", count: 2_000),
        hostAlias: "Authorization: Bearer hidden"),
      metadata: ["display_name": .string("notes.txt"), "source_name": .string("token=private"),
                 "destination_name": .string("/remote/notes.txt"), "payload": .string("RAW_PAYLOAD"),
                 "resource_id": .string("RAW_ID")]))
    let projected = String(reflecting: context)
    for secret in ["secret", "hidden", "private", "RAW_PAYLOAD", "RAW_ID"] {
      #expect(!projected.contains(secret))
    }
    #expect(context.details.allSatisfy { $0.value.count <= 512 && !$0.value.contains("\n") })
    #expect(context.details.contains { $0.label == "Target" && $0.value == "notes.txt" })
  }

  @Test func emptyAndLegacyEventsDoNotInventTargets() {
    let draft = ActivityEventDraft(category: .system, eventType: "old", severity: .info,
      status: .succeeded, summary: "Old event", context: .init(paneTitle: " \n"),
      metadata: ["display_name": .number(42)])
    let context = ActivityHistoryContext(draft: draft)
    #expect(context.summary == nil)
    #expect(context.details.isEmpty)
  }

  @Test func duplicateDirectoryAndCompactLabelsAreOmitted() {
    let context = ActivityHistoryContext(draft: .init(category: .git, eventType: "git.operation",
      severity: .info, status: .succeeded, summary: "Fetch", context: .init(
        paneTitle: "ibudo", cwd: "/work/ibudo", repoPath: "/work/ibudo")))
    #expect(context.summary == "ibudo")
    #expect(!context.details.contains { $0.label == "Directory" })
  }
}
