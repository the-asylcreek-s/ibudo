import Foundation

enum SSHCredentialPrivacySentinels {
  static let add = "CREDENTIAL_ADD_SECRET_7A9D"
  static let edit = "CREDENTIAL_EDIT_SECRET_4F2B"
  static let cancel = "CREDENTIAL_CANCEL_SECRET_8C6E"
  static let replacement = "CREDENTIAL_REPLACE_SECRET_3D1A"
  static let reuse = "CREDENTIAL_REUSE_SECRET_9B5F"
  static let deletion = "CREDENTIAL_DELETE_SECRET_2E8C"
  static let failure = "CREDENTIAL_FAILURE_SECRET_6A4D"
  static let duplication = "CREDENTIAL_DUPLICATE_SECRET_1F7B"

  static let values = [
    add, edit, cancel, replacement, reuse, deletion, failure, duplication,
  ]
}
