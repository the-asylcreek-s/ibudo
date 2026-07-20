import Darwin
import Foundation

enum SSHSecretPTYWriter {
  typealias WriteOperation = (Int32, UnsafeRawPointer?, Int) -> Int

  static func write(
    _ data: Data,
    to fileDescriptor: Int32,
    using writeOperation: WriteOperation = Darwin.write
  ) -> SSHSecretDeliveryResult {
    data.withUnsafeBytes { bytes in
      var writtenByteCount = 0

      while writtenByteCount < bytes.count {
        let result = writeOperation(
          fileDescriptor,
          bytes.baseAddress?.advanced(by: writtenByteCount),
          bytes.count - writtenByteCount
        )
        if result > 0 {
          writtenByteCount += result
          continue
        }
        if result == -1 && errno == EINTR {
          continue
        }
        return writtenByteCount == 0 ? .failedBeforeDelivery : .failedMayBePartial
      }

      return .delivered
    }
  }
}
