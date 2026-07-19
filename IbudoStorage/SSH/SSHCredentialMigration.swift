import Foundation

extension DatabaseMigration {
  public static let sshCredentialSchema = DatabaseMigration(
    version: 9,
    identifier: "009_ssh_credentials",
    statements: [
      "ALTER TABLE ssh_profile_credential_links RENAME TO ssh_profile_credential_links_legacy_invalid",
      """
      CREATE TABLE ssh_credentials (
        id TEXT PRIMARY KEY NOT NULL CHECK (
          length(id) = 36 AND substr(id, 9, 1) = '-' AND substr(id, 14, 1) = '-'
          AND substr(id, 19, 1) = '-' AND substr(id, 24, 1) = '-'
          AND length(replace(id, '-', '')) = 32
          AND lower(replace(id, '-', '')) NOT GLOB '*[^0-9a-f]*'
        ),
        created_at REAL NOT NULL CHECK (
          typeof(created_at) IN ('real', 'integer')
          AND created_at > -1.7976931348623157e308
          AND created_at < 1.7976931348623157e308
        ),
        updated_at REAL NOT NULL CHECK (
          typeof(updated_at) IN ('real', 'integer')
          AND updated_at > -1.7976931348623157e308
          AND updated_at < 1.7976931348623157e308
          AND updated_at >= created_at
        )
      )
      """,
      """
      CREATE TABLE ssh_profile_credential_links (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        purpose TEXT NOT NULL CHECK (
          purpose IN ('login_password', 'private_key_passphrase', 'administrator_password')
        ),
        credential_id TEXT NOT NULL REFERENCES ssh_credentials(id) ON DELETE RESTRICT,
        PRIMARY KEY (profile_id, purpose)
      )
      """,
      """
      CREATE TABLE ssh_credential_pending_deletions (
        credential_id TEXT PRIMARY KEY NOT NULL CHECK (
          length(credential_id) = 36
          AND substr(credential_id, 9, 1) = '-' AND substr(credential_id, 14, 1) = '-'
          AND substr(credential_id, 19, 1) = '-' AND substr(credential_id, 24, 1) = '-'
          AND length(replace(credential_id, '-', '')) = 32
          AND lower(replace(credential_id, '-', '')) NOT GLOB '*[^0-9a-f]*'
        ),
        created_at REAL NOT NULL CHECK (
          typeof(created_at) IN ('real', 'integer')
          AND created_at > -1.7976931348623157e308
          AND created_at < 1.7976931348623157e308
        )
      )
      """,
    ])

  public static let sshCredentialFixedPolicyCleanup = DatabaseMigration(
    version: 10,
    identifier: "010_ssh_credential_fixed_policy_cleanup",
    statements: ["DROP TABLE IF EXISTS ssh_credential_pending_policy_reconciliations"],
    conditionalStatements: [
      DatabaseMigrationConditionalStatement(
        table: "ssh_credentials",
        column: "declared_protection_policy",
        statement: "ALTER TABLE ssh_credentials DROP COLUMN declared_protection_policy")
    ])
}
