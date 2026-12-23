import Foundation

/// Identifies the bytes an image preview shows. Equal versions have equal bytes, so a cached image
/// at the current version needs no read.
public enum GitImageVersion: Sendable, Equatable {
  case blob(String)
  case file(size: Int64, modTimeNS: Int64)
}

/// A read that fails for now throws instead, so a cached image stays on screen.
public enum GitImagePreviewRead: Sendable, Equatable {
  /// The caller's known version is still current.
  case unchanged
  /// `version` is nil when the backend reports no modification time.
  case loaded(Data, version: GitImageVersion?)
  /// There is no file to preview, or it is over the size limit.
  case unavailable
}
