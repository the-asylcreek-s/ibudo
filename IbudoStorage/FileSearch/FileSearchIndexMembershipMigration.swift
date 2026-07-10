import Foundation

extension DatabaseMigration {
  public static let fileSearchIndexMembershipInvalidation = DatabaseMigration(
    version: 6,
    identifier: "006_file_search_index_membership_invalidation",
    statements: [
      "DELETE FROM search_records",
      "DELETE FROM file_tree_index",
    ]
  )
}
