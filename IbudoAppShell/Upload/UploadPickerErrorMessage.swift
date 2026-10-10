import IbudoCore

extension SSHFileUploadError {
  public var uploadPickerMessage: String {
    switch self {
    case .sourceUnavailable: "Source unavailable. Reopen the picker to select it again."
    case .sourceNotRegular:
      "Source is not a regular file. Reopen the picker to select another file."
    case .sourceChanged: "Source changed. Reopen the picker to select it again."
    case .sameFile: "Source and destination refer to the same file. Choose another folder."
    case .destinationUnavailable: "The destination folder is unavailable. Select it again."
    case .writeFailed: "Could not write the destination file. Check disk space and write permission."
    case .checksumMismatch: "The copied file did not match the source."
    case .invalidDestination: "Choose an absolute destination folder."
    case .helperUnavailable: "Remote helper is unavailable. Retry when the connection is ready."
    case .staleSession: "Connection ended or was replaced. Reopen the picker to choose a session."
    case .protocolFailure: "The remote helper returned an invalid response."
    case .idleTimeout: "Copy stopped responding."
    case .cancelled: "Cancelled"
    case .unconfirmed: "Copy status unconfirmed. Check the destination folder before copying again."
    case .remote(let code): Self.uploadProtocolMessages[code] ?? "The copy could not be completed."
    }
  }

  /// Only protocol-defined codes may be persisted; other remote errors can contain arbitrary text.
  public var uploadProtocolErrorCode: String? {
    guard case .remote(let code) = self, Self.uploadProtocolMessages[code] != nil else { return nil }
    return code
  }

  private static let uploadProtocolMessages: [String: String] = [
    "invalid_header": "The remote helper rejected the copy request.",
    "destination_unavailable": "The destination folder is unavailable. Check that it exists and is accessible.",
    "create_failed": "Could not create a file in this folder. Check write permission.",
    "cancelled": "The copy was cancelled.",
    "transfer_failed": "The file transfer was interrupted before it completed.",
    "invalid_commit": "The remote helper could not confirm the completed transfer.",
    "checksum_mismatch": "The transferred file did not match the source. Try copying it again.",
    "write_failed": "Could not finish writing the file. Check available disk space and write permission.",
    "destination_is_directory": "A folder already uses this name. Choose another name or destination.",
    "publish_failed": "Could not save the completed file at the destination. Check write permission.",
    "collision_limit": "Too many files use this name. Choose another name or destination.",
  ]

}
