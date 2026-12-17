import Foundation

extension DatabaseMigration {
  static let githubCacheTableSQL = """
      CREATE TABLE IF NOT EXISTS github_cache (
        cache_key TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """

  public static let commandUsageSchema = DatabaseMigration(
    version: 2,
    identifier: "002_command_usage_schema",
    statements: [
      """
      CREATE TABLE IF NOT EXISTS command_usage (
        action_id TEXT PRIMARY KEY,
        use_count INTEGER NOT NULL,
        last_used_at TEXT NOT NULL
      )
      """
    ]
  )
}
