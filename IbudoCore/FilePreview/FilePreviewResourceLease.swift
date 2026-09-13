import Foundation

public final class FilePreviewResourceLease: @unchecked Sendable, Equatable {
  public let url: URL
  private let cleanup: @Sendable () -> Void

  public init(url: URL, cleanup: @escaping @Sendable () -> Void) {
    self.url = url
    self.cleanup = cleanup
  }

  deinit { cleanup() }

  public static func == (lhs: FilePreviewResourceLease, rhs: FilePreviewResourceLease) -> Bool {
    lhs === rhs
  }
}
