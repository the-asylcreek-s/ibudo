import Foundation

/// Keep private GUI sockets out of legacy forkpty children, including the window
/// between socket creation and setting close-on-exec on Darwin.
public enum NativeDescriptorInheritance {
  private static let lock = NSLock()

  public static func withCreationOrFork<Value>(_ body: () throws -> Value) rethrows -> Value {
    try lock.withLock(body)
  }
}
