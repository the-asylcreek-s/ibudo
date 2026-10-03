import IbudoCore
import XCTest

@MainActor
extension ChangesPaneRuntimeHarness {
  func completeNextFile(with file: DiffFile) {
    completeNextFile(with: .success(file))
  }

  func waitUntil(
    _ description: String = "Changes pane condition",
    timeout: Duration = .seconds(2),
    file: StaticString = #filePath,
    line: UInt = #line,
    _ predicate: @escaping @MainActor () -> Bool
  ) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !predicate() {
      guard clock.now < deadline else {
        XCTFail("Timed out waiting for \(description)", file: file, line: line)
        return
      }
      await Task.yield()
    }
  }
}
