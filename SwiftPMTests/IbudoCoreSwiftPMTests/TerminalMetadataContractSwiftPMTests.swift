import Foundation
import IbudoCore
import Testing

@Suite("Terminal metadata contracts")
struct TerminalMetadataContractSwiftPMTests {
  @Test func terminalPaneContextDefaultsMetadata() {
    let context = TerminalPaneContext(requestedCWD: "/repo")

    #expect(context.requestedCWD == "/repo")
    #expect(context.reportedCWD == nil)
    #expect(context.effectiveCWD == "/repo")
    #expect(context.titleMetadata.programTitle == nil)
    #expect(context.metadataSnapshot.titleSource == .fallback)
    #expect(context.shellIntegrationStatus == .requested)
  }

  @Test func terminalPaneContextDecodesOldShapeWithMetadataDefaults() throws {
    let data = #"{"requestedCWD":"/repo","reportedCWD":"/repo/app"}"#.data(using: .utf8)!

    let context = try JSONDecoder().decode(TerminalPaneContext.self, from: data)

    #expect(context.requestedCWD == "/repo")
    #expect(context.reportedCWD == "/repo/app")
    #expect(context.titleMetadata == TerminalTitleMetadata())
    #expect(context.shellIntegrationStatus == .requested)
    #expect(context.environmentOverrides.isEmpty)
    #expect(context.terminalProfileID == nil)
    #expect(context.startupIntent == .localShell)
  }

  @Test func terminalTitleMetadataCapsProgramTitle() {
    let title = String(repeating: "a", count: 200)
    let metadata = TerminalTitleMetadata(
      programTitle: title,
      lastReportedTitle: title,
      lastAcceptedAt: Date(timeIntervalSince1970: 10)
    )

    #expect(metadata.programTitle?.count == 160)
    #expect(metadata.lastReportedTitle?.count == 160)
  }

  @Test func terminalTitleMetadataCapsDecodedTitles() throws {
    let title = String(repeating: "a", count: 200)
    let data =
      #"{"programTitle":"\#(title)","lastReportedTitle":"\#(title)","lastAcceptedAt":10}"#
      .data(using: .utf8)!

    let metadata = try JSONDecoder().decode(TerminalTitleMetadata.self, from: data)

    #expect(metadata.programTitle?.count == 160)
    #expect(metadata.lastReportedTitle?.count == 160)
  }

  @Test func terminalTitleMetadataCapsAssignedTitles() {
    let title = String(repeating: "a", count: 200)
    var metadata = TerminalTitleMetadata()

    metadata.programTitle = title
    metadata.lastReportedTitle = title

    #expect(metadata.programTitle?.count == 160)
    #expect(metadata.lastReportedTitle?.count == 160)
  }

  @Test func terminalMetadataSnapshotReportsEffectiveCWD() {
    let snapshot = TerminalMetadataSnapshot(
      requestedCWD: "/repo",
      reportedCWD: "/repo/app",
      titleMetadata: TerminalTitleMetadata(programTitle: "zsh"),
      titleSource: .program
    )

    #expect(snapshot.effectiveCWD == "/repo/app")
    #expect(snapshot.titleMetadata.programTitle == "zsh")
    #expect(snapshot.titleSource == .program)
  }
}
