import IbudoCore

extension SSHRemoteFilesError {
  var uploadPickerMessage: String {
    switch self {
    case .unavailable, .helperFailure:
      "The remote connection is unavailable. Reconnect, then reopen the picker."
    case .staleContext:
      "The remote connection changed. Reopen the picker to choose the current session."
    case .protocolFailure:
      "The remote helper returned an invalid folder response. Reconnect and try again."
    case .deadline:
      "The remote folder did not respond in time. Check the connection and retry."
    case .cancelled:
      "Folder loading was cancelled. Retry to load it again."
    case .readFailure(let failure):
      switch failure {
      case .notFound:
        "This folder does not exist. Choose an existing folder or correct the path and retry."
      case .permissionDenied:
        "Permission denied. Choose a folder you can access or check its permissions and retry."
      case .notDirectory, .isDirectory, .exists:
        "This path is not a usable folder. Choose a different folder."
      case .invalidPath:
        "This folder cannot be read. Check its path, and names inside it for control characters."
      case .fileChanged:
        "The folder changed while loading. Retry to load its current contents."
      case .tooBroad:
        "This folder is too broad to use. Choose a smaller subfolder."
      case .tooLarge:
        "This folder is too large to list. Enter the path of a smaller subfolder."
      case .unsupportedEncoding, .internalError:
        "The remote folder could not be read. Retry or choose another folder."
      }
    }
  }
}

extension SSHFileUploadError {
  public var uploadPickerMessage: String {
    switch self {
    case .sourceUnavailable: "Source unavailable. Reopen the picker to select it again."
    case .sourceNotRegular:
      "Source is not a regular file. Reopen the picker to select another file."
    case .sourceChanged: "Source changed. Reopen the picker to select it again."
    case .sameFile: "Source and destination refer to the same file. Choose another folder."
    case .destinationUnavailable: "The destination folder is unavailable. Select it again."
    case .folderExists: "A folder with this name already exists. Choose another name."
    case .nameTaken: "A file or link already uses this name."
    case .permissionDenied:
      "Permission denied. Check the folder's write permission or choose another folder."
    case .writeFailed:
      "Could not write to the destination. Check disk space and write permission."
    case .checksumMismatch: "The copied file did not match the source."
    case .invalidDestination: "Choose an absolute destination folder."
    case .staleDestination:
      "The destination folder was replaced. Check its contents before copying again."
    case .helperUnavailable: "Remote helper is unavailable. Retry when the connection is ready."
    case .staleSession: "Connection ended or was replaced. Reopen the picker to choose a session."
    case .connectionEnded: "The SSH connection ended. Retry to reconnect."
    case .reconnectFailed: "Could not reconnect. Check the connection, then retry."
    case .protocolFailure: "The remote helper returned an invalid response."
    case .idleTimeout: "Copy stopped responding."
    case .cancelled: "Cancelled"
    case .notStarted: "Not copied. The copy stopped or its folder was not created."
    case .unconfirmed: "Copy status unconfirmed. Check the destination folder before copying again."
    case .remote(let code): Self.uploadProtocolMessages[code] ?? "The copy could not be completed."
    }
  }

  /// Only protocol-defined codes may be persisted; other remote errors can contain arbitrary text.
  public var uploadProtocolErrorCode: String? {
    guard case .remote(let code) = self, Self.uploadProtocolMessages[code] != nil else {
      return nil
    }
    return code
  }

  private static let uploadProtocolMessages: [String: String] = [
    "invalid_header": "The remote helper rejected the copy request.",
    "destination_unavailable":
      "The destination folder is unavailable. Check that it exists and is accessible.",
    "create_failed": "Could not create a file in this folder. Check write permission.",
    "cancelled": "The copy was cancelled.",
    "transfer_failed": "The file transfer was interrupted before it completed.",
    "invalid_commit": "The remote helper could not confirm the completed transfer.",
    "checksum_mismatch": "The transferred file did not match the source. Try copying it again.",
    "write_failed":
      "Could not finish writing the file. Check available disk space and write permission.",
    "destination_is_directory":
      "A folder already uses this name. Choose another name or destination.",
    "publish_failed":
      "Could not save the completed file at the destination. Check write permission.",
    "collision_limit": "Too many files use this name. Choose another name or destination.",
  ]

}
