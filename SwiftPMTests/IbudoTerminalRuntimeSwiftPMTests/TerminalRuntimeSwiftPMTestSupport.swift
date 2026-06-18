import Testing

func XCTAssertEqual<T: Equatable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual == expected)
}

func XCTAssertNotEqual<T: Equatable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual != expected)
}

func XCTAssertTrue(_ condition: Bool) {
  #expect(condition)
}

func XCTAssertLessThan<T: Comparable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual < expected)
}
