import Foundation

extension DatabaseMigration {
  public static let sshProfileSchema = DatabaseMigration(
    version: 7,
    identifier: "007_ssh_profiles",
    statements: [
      """
      CREATE TABLE ssh_profiles (
        id TEXT PRIMARY KEY NOT NULL,
        profile_revision INTEGER NOT NULL,
        display_name TEXT NOT NULL,
        address TEXT NOT NULL,
        username TEXT,
        port INTEGER,
        authentication_mode TEXT NOT NULL,
        identities_only TEXT,
        add_keys_to_agent TEXT,
        permit_local_command TEXT,
        local_command TEXT,
        is_favorite INTEGER NOT NULL,
        source_id TEXT,
        source_host_selector TEXT,
        source_declaration_start_line INTEGER,
        source_declaration_end_line INTEGER,
        source_kind TEXT,
        source_importer_version INTEGER,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        last_successful_connection_at REAL
      )
      """,
      """
      CREATE TABLE ssh_profile_identity_files (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        path TEXT NOT NULL,
        PRIMARY KEY (profile_id, position)
      )
      """,
      """
      CREATE TABLE ssh_profile_tags (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        tag TEXT NOT NULL,
        PRIMARY KEY (profile_id, position)
      )
      """,
      """
      CREATE TABLE ssh_profile_credential_links (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        credential_id TEXT NOT NULL,
        PRIMARY KEY (profile_id, position)
      )
      """,
      """
      CREATE TABLE ssh_profile_set_env (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        name TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (profile_id, position)
      )
      """,
      """
      CREATE TABLE ssh_profile_provenance_spans (
        profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        source_id TEXT NOT NULL,
        start_line INTEGER NOT NULL,
        end_line INTEGER NOT NULL,
        PRIMARY KEY (profile_id, position)
      )
      """,
    ]
  )
}

extension DatabaseMigration {
  public static let sshProfileTransportOptions = DatabaseMigration(
    version: 11,
    identifier: "011_ssh_profile_transport_options",
    statements: [
      "ALTER TABLE ssh_profiles ADD COLUMN proxy_command TEXT",
      "ALTER TABLE ssh_profiles ADD COLUMN connect_timeout INTEGER",
      "ALTER TABLE ssh_profiles ADD COLUMN strict_host_key_checking TEXT",
      "ALTER TABLE ssh_profiles ADD COLUMN user_known_hosts_file TEXT",
      "ALTER TABLE ssh_profiles ADD COLUMN log_level TEXT",
    ])
}
