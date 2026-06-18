import Testing

func expectEqual<T: Equatable>(
  _ actual: @autoclosure () throws -> T,
  _ expected: @autoclosure () throws -> T
) {
  do {
    #expect(try actual() == expected())
  } catch {
    Issue.record(error)
  }
}

func expectEqual<T: Equatable>(
  _ actual: @autoclosure () throws -> T,
  _ expected: @autoclosure () throws -> T,
  _ message: @autoclosure () -> String
) {
  do {
    #expect(try actual() == expected(), Comment(rawValue: message()))
  } catch {
    Issue.record(error)
  }
}

func expectNotEqual<T: Equatable>(
  _ actual: @autoclosure () throws -> T,
  _ expected: @autoclosure () throws -> T
) {
  do {
    #expect(try actual() != expected())
  } catch {
    Issue.record(error)
  }
}

func expectTrue(_ condition: @autoclosure () throws -> Bool) {
  do {
    #expect(try condition())
  } catch {
    Issue.record(error)
  }
}

func expectTrue(
  _ condition: @autoclosure () throws -> Bool,
  _ message: @autoclosure () -> String
) {
  do {
    #expect(try condition(), Comment(rawValue: message()))
  } catch {
    Issue.record(error)
  }
}

func expectFalse(_ condition: @autoclosure () throws -> Bool) {
  do {
    #expect(!(try condition()))
  } catch {
    Issue.record(error)
  }
}

func expectFalse(
  _ condition: @autoclosure () throws -> Bool,
  _ message: @autoclosure () -> String
) {
  do {
    #expect(!(try condition()), Comment(rawValue: message()))
  } catch {
    Issue.record(error)
  }
}

func expectNil<T>(_ value: @autoclosure () throws -> T?) {
  do {
    #expect(try value() == nil)
  } catch {
    Issue.record(error)
  }
}

func expectNotNil<T>(_ value: @autoclosure () throws -> T?) {
  do {
    #expect(try value() != nil)
  } catch {
    Issue.record(error)
  }
}

func expectNotNil<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String) {
  do {
    #expect(try value() != nil, Comment(rawValue: message()))
  } catch {
    Issue.record(error)
  }
}

func expectLessThan<T: Comparable>(
  _ actual: @autoclosure () throws -> T,
  _ expected: @autoclosure () throws -> T
) {
  do {
    #expect(try actual() < expected())
  } catch {
    Issue.record(error)
  }
}

func expectLessThanOrEqual<T: Comparable>(
  _ actual: @autoclosure () throws -> T,
  _ expected: @autoclosure () throws -> T
) {
  do {
    #expect(try actual() <= expected())
  } catch {
    Issue.record(error)
  }
}

func expectThrowsError<T>(
  _ expression: @autoclosure () throws -> T,
  _ handler: (Error) -> Void = { _ in }
) {
  do {
    _ = try expression()
    Issue.record("Expected error")
  } catch {
    handler(error)
  }
}
