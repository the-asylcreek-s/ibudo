import Foundation
import IbudoPaneRuntime
import Testing

@MainActor
struct WorkspaceTabStoreSwiftPMTests {
  @Test func testCopiedDeterministicWorkspaceTabIDGeneratorsAdvanceIndependently() {
    var first = WorkspaceTabIDGenerator.deterministic(prefix: "tab")
    var second = first

    #expect(first.nextID() == "tab-1")
    #expect(second.nextID() == "tab-1")
    #expect(first.nextID() == "tab-2")
    #expect(second.nextID() == "tab-2")
  }
}
