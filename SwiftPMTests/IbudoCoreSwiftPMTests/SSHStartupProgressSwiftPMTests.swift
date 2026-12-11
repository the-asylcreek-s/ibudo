import Foundation
import IbudoCore
import Testing

@Suite("SSHStartupProgressSwiftPMTests")
struct SSHStartupProgressSwiftPMTests {
  @Test(arguments: [false, true]) func warmAndColdHistoriesOnlyIncludeObservedInstallation(
    cold: Bool
  ) {
    var progress = fixture()
    apply(.checkingEnvironment, to: &progress, at: 1)
    apply(.environmentChecked, to: &progress, at: 2)
    if cold {
      apply(.installingIntegration, to: &progress, at: 3)
      apply(.integrationInstalled, to: &progress, at: 4)
    }
    apply(.startingServices, to: &progress, at: 5)
    apply(.helperReady, to: &progress, at: 6)
    #expect(progress.phase == .running(.enablingDirectoryTracking))
    #expect(progress.completedStages.contains(.installingIntegration) == cold)
    #expect(progress.helperReadyAt == Date(timeIntervalSince1970: 6))
    apply(.directoryTrackingAccepted, to: &progress, at: 7)
    #expect(progress.phase == .ready)
    #expect(progress.completedStages.last == .enablingDirectoryTracking)
  }

  @Test func deadlineBeginsAtHelperReadyAndLateAuthenticatedReportRecovers() {
    var progress = fixture()
    apply(.activationDeadline, to: &progress, at: 60)
    #expect(progress.phase == .running(.connecting))
    apply(.helperReady, to: &progress, at: 100)
    apply(.activationDeadline, to: &progress, at: 129)
    #expect(progress.isRunning)
    apply(.activationDeadline, to: &progress, at: 130)
    #expect(progress.phase == .directoryTrackingInactive)
    apply(.directoryTrackingAccepted, to: &progress, at: 150)
    #expect(progress.phase == .ready)
    apply(.directoryTrackingCleared, to: &progress, at: 151)
    #expect(progress.phase == .directoryTrackingInactive)
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 200)) == 150)
    #expect(progress.hasReportedDirectory)
  }

  @Test func stopsRejectLaterStagesAndOldGenerations() {
    var progress = fixture()
    let original = progress
    progress.apply(
      .helperReady, processGeneration: SSHProcessGeneration(),
      capabilityGeneration: progress.capabilityGeneration, at: Date())
    #expect(progress == original)
    progress.apply(
      .helperReady, processGeneration: progress.processGeneration,
      capabilityGeneration: SSHCapabilityConnectionGeneration(), at: Date())
    #expect(progress == original)
    apply(.stopped(.remoteServicesUnavailable(.deadline)), to: &progress, at: 2)
    apply(.helperReady, to: &progress, at: 3)
    apply(.directoryTrackingAccepted, to: &progress, at: 4)
    #expect(progress.phase == .stopped(.remoteServicesUnavailable(.deadline)))
    #expect(!progress.isRunning)
  }

  @Test func replacementResetsHistoryAndTimestamps() {
    var progress = fixture()
    apply(.helperReady, to: &progress, at: 2)
    apply(.directoryTrackingAccepted, to: &progress, at: 3)
    let replacement = SSHStartupProgress(
      paneContentID: progress.paneContentID,
      processGeneration: SSHProcessGeneration(),
      capabilityGeneration: SSHCapabilityConnectionGeneration(),
      startedAt: Date(timeIntervalSince1970: 40))
    #expect(replacement.completedStages.isEmpty)
    #expect(replacement.helperReadyAt == nil)
    #expect(replacement.settledAt == nil)
    #expect(!replacement.hasReportedDirectory)
    #expect(replacement.settledAt == nil)
    #expect(replacement.elapsed(at: Date(timeIntervalSince1970: 42)) == 2)
  }

  @Test func readyDurationSurvivesDirectoryLossAndConnectionEnd() {
    var progress = fixture()
    apply(.helperReady, to: &progress, at: 2)
    apply(.directoryTrackingAccepted, to: &progress, at: 3)
    #expect(!progress.isRunning)
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 20)) == 3)
    apply(.directoryTrackingCleared, to: &progress, at: 21)
    apply(.directoryTrackingAccepted, to: &progress, at: 22)
    apply(.stopped(.remoteServicesEnded), to: &progress, at: 25)
    apply(.stopped(.connectionEnded), to: &progress, at: 30)
    #expect(progress.phase == .stopped(.connectionEnded))
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 40)) == 3)
  }

  @Test(arguments: [SSHStartupFailure.remoteServicesUnavailable(nil),
                    .remoteServicesDegraded(.deadline), .remoteServicesEnded])
  func helperFailureFreezesStartupDuration(reason: SSHStartupFailure) {
    var progress = fixture()
    apply(.stopped(reason), to: &progress, at: 5)
    #expect(!progress.isRunning)
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 20)) == 5)
    apply(.stopped(.connectionEnded), to: &progress, at: 30)
    #expect(progress.phase == .stopped(.connectionEnded))
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 40)) == 5)
  }

  @Test(arguments: [
    SSHStartupFailure.connectionFailed, .connectionLost, .connectionEnded, .connectionCancelled,
  ])
  func transportEndFreezesElapsedExactlyOnce(reason: SSHStartupFailure) {
    var progress = fixture()
    apply(.stopped(reason), to: &progress, at: 10)
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 20)) == 10)
    apply(.stopped(reason), to: &progress, at: 30)
    apply(.stopped(.connectionCancelled), to: &progress, at: 40)
    #expect(progress.phase == .stopped(reason))
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 50)) == 10)
  }

  @Test func helperReplacementPreservesDurationAndRejectsOldGeneration() throws {
    var progress = fixture()
    apply(.helperReady, to: &progress, at: 2)
    apply(.directoryTrackingAccepted, to: &progress, at: 3)
    let completed = progress
    progress.attachCapabilityGeneration(SSHCapabilityConnectionGeneration())
    let replacement = progress
    #expect(progress.helperReadyAt == nil)
    #expect(progress.completedStages.isEmpty)
    progress.apply(
      .stopped(.remoteServicesEnded), processGeneration: completed.processGeneration,
      capabilityGeneration: completed.capabilityGeneration, at: Date(timeIntervalSince1970: 20))
    #expect(progress == replacement)
    apply(.helperReady, to: &progress, at: 21)
    apply(.directoryTrackingAccepted, to: &progress, at: 22)
    progress.attachCapabilityGeneration(try #require(progress.capabilityGeneration))
    #expect(progress.phase == .ready)
    #expect(progress.elapsed(at: Date(timeIntervalSince1970: 40)) == 3)
  }

  @Test(arguments: [
    (SSHStartupFailure.connectionFailed, SSHConnectionAttention.lost, true),
    (.connectionLost, .lost, true), (.connectionEnded, .lost, true),
    (.connectionCancelled, .lost, true),
    (.remoteServicesUnavailable(nil), .helperDown, false),
    (.remoteServicesDegraded(.deadline), .helperDown, false), (.remoteServicesEnded, .helperDown, false),
  ])
  func stopsSeparateADeadHelperFromADeadConnection(
    reason: SSHStartupFailure, attention: SSHConnectionAttention, isOver: Bool
  ) {
    var progress = fixture()
    apply(.stopped(reason), to: &progress, at: 5)
    #expect(progress.attention == attention)
    #expect(progress.connectionIsOver == isOver)
  }

  @Test func onlyAStartingConnectionAsksForAttentionBeforeItStops() {
    var progress = fixture()
    #expect(progress.attention == .connecting)
    apply(.helperReady, to: &progress, at: 1)
    apply(.directoryTrackingAccepted, to: &progress, at: 2)
    #expect(progress.attention == nil)
    apply(.directoryTrackingCleared, to: &progress, at: 3)
    #expect(progress.phase == .directoryTrackingInactive)
    #expect(progress.attention == nil)
  }

  private func fixture() -> SSHStartupProgress {
    SSHStartupProgress(
      paneContentID: "pane", processGeneration: SSHProcessGeneration(),
      capabilityGeneration: SSHCapabilityConnectionGeneration(),
      startedAt: Date(timeIntervalSince1970: 0))
  }

  private func apply(
    _ event: SSHStartupEvent, to progress: inout SSHStartupProgress, at seconds: TimeInterval
  ) {
    progress.apply(
      event, processGeneration: progress.processGeneration,
      capabilityGeneration: progress.capabilityGeneration, at: Date(timeIntervalSince1970: seconds))
  }
}
