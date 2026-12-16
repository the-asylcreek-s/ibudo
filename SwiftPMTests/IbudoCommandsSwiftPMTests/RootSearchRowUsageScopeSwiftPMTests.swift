import IbudoCommands
import Testing

struct RootSearchRowUsageScopeSwiftPMTests {
  private static func itemRow() -> RootSearchRow {
    RootSearchRow(
      id: "file:/repo:a.swift", kind: .file, title: "a.swift", subtitle: nil, category: "Files",
      typeLabel: "File", actionID: nil,
      primaryAction: RootSearchRowFixture.action().primaryAction, secondaryActions: [],
      usageID: RootSearchRow.itemUsageID("file", "/repo", "a.swift"))
  }

  @Test
  func nilOwnerKeepsTheRowUnchanged() {
    let row = Self.itemRow()
    #expect(row.scopingUsage(toOwner: nil) == row)
  }

  @Test
  func eachOwnerGetsItsOwnUsageID() {
    let row = Self.itemRow()
    let first = row.scopingUsage(toOwner: "server-a")
    let second = row.scopingUsage(toOwner: "server-b")
    #expect(first.usageID != row.usageID)
    #expect(first.usageID != second.usageID)
    #expect(RootSearchRow.isOwnerScopedUsageID(first.usageID))
    #expect(!RootSearchRow.isOwnerScopedUsageID(row.usageID))
    #expect(first.id == row.id)
  }

  @Test
  func scopingTwiceKeepsTheFirstScope() {
    let once = Self.itemRow().scopingUsage(toOwner: "server-a")
    #expect(once.scopingUsage(toOwner: "server-a") == once)
  }

  @Test
  func registryActionIDsAreNotScoped() {
    let row = RootSearchRowFixture.action(actionID: "settings.open")
    #expect(row.scopingUsage(toOwner: "server-a") == row)
  }
}
