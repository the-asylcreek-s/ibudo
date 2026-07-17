import Foundation

extension DatabaseMigration {
  public static let sshProfileLaunchAttemptSchema = DatabaseMigration(
    version: 8,
    identifier: "008_ssh_profile_launch_attempt",
    statements: [
      "ALTER TABLE ssh_profiles ADD COLUMN last_launch_attempt_at REAL"
    ]
  )
}
