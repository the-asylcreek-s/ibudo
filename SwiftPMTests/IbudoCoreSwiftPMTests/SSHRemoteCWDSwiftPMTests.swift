import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCWDSwiftPMTests")
struct SSHRemoteCWDSwiftPMTests {
  @Test
  func reportPathValidationIsLexicalAndUtf8Bounded() throws {
    let reporter = try SSHRemoteCWDReporterInstanceID("reporter")
    let accepted = SSHRemoteCWDReportInput(
      reporterInstanceID: reporter,
      reportSequence: 0,
      shell: .bash,
      path: "/" + String(repeating: "a", count: 4_095)
    )
    #expect(accepted.validationError == nil)

    for path in [
      "", "relative", "/bad\0path", "/" + String(repeating: "a", count: 4_096),
    ] {
      let report = SSHRemoteCWDReportInput(
        reporterInstanceID: reporter,
        reportSequence: 1,
        shell: .zsh,
        path: path
      )
      #expect(report.validationError == .invalidPath)
    }
  }

  @Test
  func snapshotBindsRuntimeAndDerivesTrustedAuthorityFromLaunchIdentity() throws {
    let binding = Binding(identity: SSHPaneLaunchIdentity.testProfile(address: "prod.example.com"))
    let snapshot = try binding.snapshot(reporter: "binding", sequence: 0, path: "/srv")
    #expect(snapshot?.paneContentID == binding.paneContentID)
    #expect(snapshot?.processGeneration == binding.processGeneration)
    #expect(snapshot?.capabilityConnectionGeneration == binding.capabilityGeneration)
    #expect(snapshot?.remoteCapabilitySessionID == binding.sessionID)
    #expect(snapshot?.reporterInstanceID.rawValue == "binding")
    #expect(snapshot?.reportSequence == 0)
    #expect(
      snapshot?.location
        == RemoteLocation(
          authority: "prod.example.com", path: "/srv", trust: .reported
        ))

    let profile = try SSHProfile(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let profileBinding = Binding(identity: try SSHPaneLaunchIdentity(profile: profile))
    let profileSnapshot = try profileBinding.snapshot(
      reporter: "profile", sequence: 0, path: "/home/deploy")
    #expect(profileSnapshot?.location.authority == "deploy@prod.example.com:2222")
    #expect(profileSnapshot?.location.trust == .reported)
  }

  @Test
  func helperSnapshotDecodesTheFallbackAndOlderHelpersWithoutOne() throws {
    let current = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from: Data(
        #"{"generation":"g","sessionID":"s","state":"ready","fallbackCwd":"/srv/sub"}"#.utf8))
    #expect(current.fallbackCwd == "/srv/sub")
    let older = try JSONDecoder().decode(
      ServerSSHHelperSnapshot.self,
      from: Data(#"{"generation":"g","sessionID":"s","state":"ready"}"#.utf8))
    #expect(older.fallbackCwd == nil)
  }

  @Test
  func helperFallbackPathMustBeAbsolutePrintableAndBounded() {
    let identity = SSHPaneLaunchIdentity.testProfile(address: "prod.example.com")
    let location = RemoteLocation(helperFallbackPath: "/srv/sub", launchIdentity: identity)
    #expect(location == RemoteLocation(authority: "prod.example.com", path: "/srv/sub", trust: .reported))
    for path in [nil, "", "relative", "/a\nb", "/a\0b", "/" + String(repeating: "a", count: 4_096)] {
      #expect(RemoteLocation(helperFallbackPath: path, launchIdentity: identity) == nil)
    }
  }

  private struct Binding {
    let paneContentID: PaneContentID = "pane-1"
    let processGeneration = SSHProcessGeneration()
    let capabilityGeneration = SSHCapabilityConnectionGeneration()
    let sessionID = "session-1"
    let identity: SSHPaneLaunchIdentity

    init(identity: SSHPaneLaunchIdentity = SSHPaneLaunchIdentity.testProfile(address: "prod")) {
      self.identity = identity
    }

    func snapshot(reporter: String, sequence: UInt64, path: String) throws -> SSHRemoteCWDSnapshot? {
      let report = try JSONDecoder().decode(
        ServerSSHHelperSnapshot.CWD.self,
        from: Data(
          """
          {"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"\(reporter)",
          "reportSequence":\(sequence),"shell":"zsh","path":"\(path)"}
          """.utf8))
      return SSHRemoteCWDSnapshot(
        ownerReport: report, paneContentID: paneContentID, processGeneration: processGeneration,
        capabilityConnectionGeneration: capabilityGeneration, remoteCapabilitySessionID: sessionID,
        launchIdentity: identity)
    }
  }
}
