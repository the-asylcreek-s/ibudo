import IbudoCore
import Testing

@Suite("SSHProcessLifecycleContractSwiftPMTests")
struct SSHProcessLifecycleContractSwiftPMTests {
  @Test
  func processStateContainsExactlySixLocallyProvableStates() {
    #expect(
      SSHProcessState.allCases
        == [.notStarted, .launching, .running, .exited, .cancelled, .launchFailed]
    )
  }

  @Test
  func reducerAllowsOnlyTheSixStateLifecycleGraph() throws {
    let generation = SSHProcessGeneration()
    let initial = SSHProcessLifecycleSnapshot(generation: generation)

    let launching = try #require(
      SSHProcessLifecycleReducer.reduce(
        initial,
        event: .launchRequested(generation: generation)
      )
    )
    #expect(launching.state == .launching)
    #expect(
      SSHProcessLifecycleReducer.reduce(
        initial,
        event: .execSucceeded(generation: generation)
      ) == nil
    )

    let running = try #require(
      SSHProcessLifecycleReducer.reduce(
        launching,
        event: .execSucceeded(generation: generation)
      )
    )
    #expect(running.state == .running)

    let exited = try #require(
      SSHProcessLifecycleReducer.reduce(
        running,
        event: .processExited(generation: generation, disposition: .exitStatus(0))
      )
    )
    #expect(exited.state == .exited)
    #expect(exited.exitDisposition == .exitStatus(0))

    let failed = try #require(
      SSHProcessLifecycleReducer.reduce(
        launching,
        event: .launchFailed(generation: generation, code: .execFailed)
      )
    )
    #expect(failed.state == .launchFailed)
    #expect(failed.launchFailureCode == .execFailed)

    let cancelledWhileLaunching = try #require(
      SSHProcessLifecycleReducer.reduce(
        launching,
        event: .cancelled(generation: generation)
      )
    )
    let cancelledWhileRunning = try #require(
      SSHProcessLifecycleReducer.reduce(
        running,
        event: .cancelled(generation: generation)
      )
    )
    #expect(cancelledWhileLaunching.state == .cancelled)
    #expect(cancelledWhileRunning.state == .cancelled)

    let terminalSnapshots = [exited, failed, cancelledWhileLaunching, cancelledWhileRunning]
    for terminal in terminalSnapshots {
      #expect(
        SSHProcessLifecycleReducer.reduce(
          terminal,
          event: .cancelled(generation: generation)
        ) == nil
      )
    }
  }

  @Test
  func reducerRejectsStaleAndReplacementGenerations() throws {
    let activeGeneration = SSHProcessGeneration()
    let otherGeneration = SSHProcessGeneration()
    let initial = SSHProcessLifecycleSnapshot(generation: activeGeneration)

    #expect(
      SSHProcessLifecycleReducer.reduce(
        initial,
        event: .launchRequested(generation: otherGeneration)
      ) == nil
    )

    let launching = try #require(
      SSHProcessLifecycleReducer.reduce(
        initial,
        event: .launchRequested(generation: activeGeneration)
      )
    )
    #expect(
      SSHProcessLifecycleReducer.reduce(
        launching,
        event: .execSucceeded(generation: otherGeneration)
      ) == nil
    )
    #expect(
      SSHProcessLifecycleReducer.reduce(
        launching,
        event: .launchFailed(generation: otherGeneration, code: .spawnFailed)
      ) == nil
    )
  }
}
