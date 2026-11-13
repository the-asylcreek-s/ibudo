import Foundation
import GRDB

@testable import IbudoStorage

/// Native codecs determine the expected failure when malformed fields overlap.
enum SSHProfileInteropFixture {
  static func insertMalformedMatrix(in database: AppDatabase) throws -> Int {
    let source =
      "source_id='/fixture',source_host_selector='host',source_declaration_start_line=1,source_declaration_end_line=2,source_kind='openssh_config',source_importer_version=1"
    let cases: [(String, [String])] = [
      ("address='-host'", []),
      ("address=' host'", []),
      ("display_name=X'FF'", []),
      ("display_name=CAST(X'FF' AS TEXT)", []),
      ("id=id", ["INSERT INTO ssh_profile_tags VALUES (?,0,CAST(X'FF' AS TEXT))"]),
      ("id=id", ["INSERT INTO ssh_profile_identity_files VALUES (?,0,CAST(X'FF' AS TEXT))"]),
      ("id=id", ["INSERT INTO ssh_profile_set_env VALUES (?,0,'NAME',CAST(X'FF' AS TEXT))"]),
      ("profile_revision='broken'", []),
      ("port='broken'", []),
      ("is_favorite=2", []),
      ("source_declaration_start_line='broken'", []),
      ("created_at='broken'", []),
      ("connect_timeout='broken'", []),
      ("last_launch_attempt_at='broken'", []),
      ("id=id", ["INSERT INTO ssh_profile_identity_files VALUES (?,0,X'FF')"]),
      ("id=id", ["INSERT INTO ssh_profile_set_env VALUES (?,0,X'FF','value')"]),
      ("id=id", ["INSERT INTO ssh_profile_provenance_spans VALUES (?,0,'/fixture','broken',2)"]),
      ("id=id", ["INSERT INTO ssh_profile_provenance_spans VALUES (?,0,'/fixture',-1,2)"]),
      ("identities_only='invalid'", []),
      ("local_command='command'", []),
      ("profile_revision=-1", []),
      ("profile_revision=0", []),
      ("port=0", []),
      ("authentication_mode='invalid'", []),
      ("id=id", ["INSERT INTO ssh_profile_identity_files VALUES (?,0,'')"]),
      ("source_id=''", []),
      ("id=id", ["INSERT INTO ssh_profile_set_env VALUES (?,0,'a-b','value')"]),
      ("id=id", ["INSERT INTO ssh_profile_provenance_spans VALUES (?,0,'',1,2)"]),
      ("username=''", []),
      ("display_name=''", []),
      ("updated_at=1", []),
      ("source_declaration_start_line=-1", []),
      ("source_importer_version=-1", []),
      ("id=id", ["INSERT INTO ssh_profile_tags VALUES (?,0,'')"]),
      (
        "id=id",
        [
          "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<257) INSERT INTO ssh_profile_identity_files SELECT ?,x,'ok' FROM n"
        ]
      ),
      (
        "id=id",
        [
          "INSERT INTO ssh_profile_credential_links VALUES (?,'login_password','EEEEEEEE-1111-2222-3333-444444444444')",
          "INSERT INTO ssh_profile_credential_links VALUES (?,'private_key_passphrase','EEEEEEEE-1111-2222-3333-444444444444')",
        ]
      ),
    ]
    let repairShapes = ["E282", "80", "FFFF", "E228A1"]
    let repairCases = repairShapes.flatMap { bytes in
      [
        (
          "display_name=''", ["INSERT INTO ssh_profile_tags VALUES (?,0,CAST(X'\(bytes)' AS TEXT))"]
        ),
        ("display_name=CAST(X'\(bytes)' AS TEXT)", [String]()),
      ]
    }
    return try database.queue.write { db in
      try db.execute(
        sql:
          "INSERT INTO ssh_credentials VALUES ('EEEEEEEE-1111-2222-3333-444444444444',1800000000,1800000000)"
      )
      var ordinal = 0
      for first in cases.indices {
        for second in first..<cases.count {
          ordinal += 1
          let id = String(format: "F0000000-1111-2222-3333-%012d", ordinal)
          try db.execute(
            sql: """
              INSERT INTO ssh_profiles (id,profile_revision,display_name,address,authentication_mode,is_favorite,created_at,updated_at)
              VALUES (?,1,'Matrix fixture','example.invalid','agent_or_default',0,1800000000,1800000000)
              """, arguments: [id])
          try db.execute(sql: "UPDATE ssh_profiles SET \(source) WHERE id=?", arguments: [id])
          for index in Set([first, second]).sorted() {
            let malformed = cases[index]
            try db.execute(
              sql: "UPDATE ssh_profiles SET \(malformed.0) WHERE id=?", arguments: [id])
            for statement in malformed.1 {
              // Two independent corruptions may target the same child slot.
              try db.execute(
                sql: statement.replacingOccurrences(
                  of: "INSERT INTO", with: "INSERT OR REPLACE INTO"), arguments: [id])
            }
          }
        }
      }
      for malformed in repairCases {
        ordinal += 1
        let id = String(format: "F0000000-1111-2222-3333-%012d", ordinal)
        try db.execute(
          sql: """
            INSERT INTO ssh_profiles (id,profile_revision,display_name,address,authentication_mode,is_favorite,created_at,updated_at)
            VALUES (?,1,'Repair fixture','example.invalid','agent_or_default',0,1800000000,1800000000)
            """, arguments: [id])
        try db.execute(sql: "UPDATE ssh_profiles SET \(malformed.0) WHERE id=?", arguments: [id])
        for statement in malformed.1 { try db.execute(sql: statement, arguments: [id]) }
      }
      return ordinal
    }
  }
}
