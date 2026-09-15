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
