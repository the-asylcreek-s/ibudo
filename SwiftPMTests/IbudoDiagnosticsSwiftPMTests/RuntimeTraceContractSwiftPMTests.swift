import Foundation
import IbudoCore
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceContractSwiftPMTests")
struct RuntimeTraceContractSwiftPMTests {

  @Test
  func idGeneratorProducesDistinctCompactIdentifiers() {
    let generator = RuntimeTraceIDGenerator()

    let first = generator.makeTraceID()
    let second = generator.makeTraceID()
    let span = generator.makeSpanID()

    #expect(first != second)
    #expect(!first.isEmpty)
    #expect(!span.isEmpty)
    #expect(!first.contains(" "))
    #expect(!span.contains(" "))
  }
}
