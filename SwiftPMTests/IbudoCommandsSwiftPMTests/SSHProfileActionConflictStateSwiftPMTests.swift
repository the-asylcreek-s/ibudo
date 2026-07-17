import Foundation
import Testing
@testable import IbudoCommands

@Suite("SSH profile prompt emission state")
struct SSHProfileActionPromptStateSwiftPMTests {
  @Test("identical prompt emissions share one acknowledgement")
  func sequentialDuplicateEmissions() {
    let state = SSHProfileActionPromptState()
    state.register(confirmationID: "same", requestKey: "request", domain: .operation)
    state.register(confirmationID: "same", requestKey: "request", domain: .operation)

    #expect(state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
    #expect(!state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
  }

  @Test("register consume interleaving permits one acknowledgement per outstanding prompt")
  func interleavedRegistrationAndConsumption() {
    let state = SSHProfileActionPromptState()
    state.register(confirmationID: "same", requestKey: "request", domain: .operation)
    state.register(confirmationID: "same", requestKey: "request", domain: .operation)
    #expect(state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
    state.register(confirmationID: "same", requestKey: "request", domain: .operation)

    #expect(state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
    #expect(!state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
  }

  @Test("capacity counts emissions and evicts oldest deterministically")
  func boundedEmissionEviction() {
    let state = SSHProfileActionPromptState()
    for index in 0...128 {
      state.register(
        confirmationID: "id-\(index)",
        requestKey: "request-\(index)",
        domain: .operation
      )
    }

    #expect(
      !state.consume(confirmationID: "id-0", requestKey: "request-0", domain: .operation)
    )
    for index in 1...128 {
      #expect(
        state.consume(
          confirmationID: "id-\(index)",
          requestKey: "request-\(index)",
          domain: .operation
        )
      )
    }
  }

  @Test("operation and conflict emissions cannot authorize each other")
  func domainSeparation() {
    let state = SSHProfileActionPromptState()
    state.register(confirmationID: "same", requestKey: "request", domain: .conflict)

    #expect(!state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
    #expect(state.consume(confirmationID: "same", requestKey: "request", domain: .conflict))
  }

  @Test("each prompt domain has an independent bounded FIFO")
  func independentDomainCapacity() {
    let state = SSHProfileActionPromptState()
    state.register(confirmationID: "operation", requestKey: "request", domain: .operation)
    for index in 0..<128 {
      state.register(
        confirmationID: "conflict-\(index)",
        requestKey: "request-\(index)",
        domain: .conflict
      )
    }

    #expect(
      state.consume(confirmationID: "operation", requestKey: "request", domain: .operation)
    )
    #expect(
      state.consume(
        confirmationID: "conflict-0",
        requestKey: "request-0",
        domain: .conflict
      )
    )
  }

  @Test("concurrent identical emissions remain bounded to one acknowledgement")
  func deterministicConcurrentRegistrationAndConsumption() {
    for _ in 0..<20 {
      let state = SSHProfileActionPromptState()
      DispatchQueue.concurrentPerform(iterations: 512) { _ in
        state.register(confirmationID: "same", requestKey: "request", domain: .operation)
      }
      let result = LockedCount()
      DispatchQueue.concurrentPerform(iterations: 256) { _ in
        if state.consume(confirmationID: "same", requestKey: "request", domain: .operation) {
          result.increment()
        }
      }
      #expect(result.value == 1)
      #expect(!state.consume(confirmationID: "same", requestKey: "request", domain: .operation))
    }
  }
}

private final class LockedCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func increment() {
    lock.withLock { count += 1 }
  }
}
