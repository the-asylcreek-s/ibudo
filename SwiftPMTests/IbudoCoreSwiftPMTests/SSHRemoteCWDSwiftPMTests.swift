import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCWDSwiftPMTests")
struct SSHRemoteCWDSwiftPMTests {
  @Test
  func channelMatchesGoCrossLanguageFixture() throws {
    let fixture =
      "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
    let channel = try SSHRemoteCWDChannel(environmentValue: fixture)

    #expect(channel.environmentValue == fixture)
  }

  @Test
  func channelRoundTripsAndAuthenticatesWithoutDebugDisclosure() throws {
    let channel = SSHRemoteCWDChannel()
    let other = SSHRemoteCWDChannel()
    let decoded = try SSHRemoteCWDChannel(environmentValue: channel.environmentValue)

    #expect(channel.environmentValue.hasPrefix("v1."))
    #expect(channel.environmentValue != other.environmentValue)
    #expect(channel.authenticates(decoded))
    #expect(!channel.authenticates(other))
    #expect(!String(reflecting: channel).contains(channel.environmentValue))
  }

  @Test
  func channelRejectsUnknownMalformedExtraAndOversizedEncodings() {
    let valid = SSHRemoteCWDChannel().environmentValue
    let fields = valid.split(separator: ".", omittingEmptySubsequences: false)

    for value in [
      "v2.\(fields[1]).\(fields[2])",
      "\(valid).extra",
      "v1.invalid!.\(fields[2])",
      "v1.\(fields[1]).",
      valid + "\n",
      valid + "\0",
      String(repeating: "a", count: SSHRemoteCWDChannel.maximumEnvironmentValueBytes + 1),
    ] {
      #expect(throws: SSHRemoteCWDChannelError.self) {
        try SSHRemoteCWDChannel(environmentValue: value)
      }
    }
  }

  @Test
  func reportPayloadAcceptsOnlyExactBoundedFields() throws {
    let data = Data(
      """
      {"reporterInstanceID":"reporter-1","reportSequence":0,"shell":"zsh","path":"/srv/logical/../app"}
      """.utf8
    )
    let report = try SSHRemoteCWDReportInput.decodePayload(data)

    #expect(report.reporterInstanceID.rawValue == "reporter-1")
    #expect(report.reportSequence == 0)
    #expect(report.shell == .zsh)
    #expect(report.path == "/srv/logical/../app")
    #expect(report.validationError == nil)

    for invalid in [
      Data(
        "{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"fish\",\"path\":\"/srv\"}"
          .utf8),
      Data(
        "{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"bash\",\"path\":\"/srv\",\"host\":\"evil\"}"
          .utf8),
      Data("{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"bash\"}".utf8),
      Data(repeating: 0x61, count: SSHRemoteCapabilityProtocolLimits.maximumFrameBytes + 1),
    ] {
      #expect(throws: SSHRemoteCWDReportDecodeError.self) {
        try SSHRemoteCWDReportInput.decodePayload(invalid)
      }
    }

    #expect(throws: SSHRemoteCWDReportDecodeError.self) {
      try SSHRemoteCWDReportInput.decodePayload(Data([0xff, 0xfe, 0xfd]))
    }

    for duplicate in [
      "{\"reporterInstanceID\":\"r\",\"reporterInstanceID\":\"other\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\"}",
      "{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"reportSequence\":1,\"shell\":\"zsh\",\"path\":\"/srv\"}",
      "{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"shell\":\"bash\",\"path\":\"/srv\"}",
      "{\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\",\"pa\\u0074h\":\"/other\"}",
    ] {
      #expect(throws: SSHRemoteCWDReportDecodeError.self) {
        try SSHRemoteCWDReportInput.decodePayload(Data(duplicate.utf8))
      }
    }
  }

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
  func helperEventAcceptsOnlyExactGenerationBoundedPayloads() throws {
    let valid = try SSHRemoteCWDHelperEvent.decodePayload(
      Data(
        """
        {"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":2,"shell":"zsh","path":"/srv/app"}
        """.utf8
      ))
    #expect(valid.configurationGeneration == 1)
    #expect(valid.report.path == "/srv/app")
    #expect(!valid.invalidCurrent)

    let invalidCurrent = try SSHRemoteCWDHelperEvent.decodePayload(
      Data(
        """
        {"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter-1","reportSequence":3,"shell":"zsh","invalidCurrent":true}
        """.utf8
      ))
    #expect(invalidCurrent.invalidCurrent)
    #expect(invalidCurrent.report.path.isEmpty)

    for payload in [
      "{\"method\":\"other\",\"configurationGeneration\":1,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\"}",
      "{\"method\":\"shell.cwd.report\",\"configurationGeneration\":2,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\",\"invalidCurrent\":true}",
      "{\"method\":\"shell.cwd.report\",\"configurationGeneration\":1,\"configurationGeneration\":1,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\"}",
      "{\"method\":\"shell.cwd.report\",\"configurationGeneration\":1,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\"}",
      "{\"method\":\"shell.cwd.report\",\"configurationGeneration\":1,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"path\":\"/srv\",\"extra\":true}",
      "{\"method\":\"shell.cwd.report\",\"configurationGeneration\":1,\"reporterInstanceID\":\"r\",\"reportSequence\":0,\"shell\":\"zsh\",\"invalidCurrent\":false}",
      "not-json",
    ] {
      #expect(throws: SSHRemoteCWDReportDecodeError.self) {
        try SSHRemoteCWDHelperEvent.decodePayload(Data(payload.utf8))
      }
    }
    #expect(throws: SSHRemoteCWDReportDecodeError.oversizedPayload) {
      try SSHRemoteCWDHelperEvent.decodePayload(
        Data(repeating: 0x61, count: SSHRemoteCapabilityProtocolLimits.maximumFrameBytes + 1)
      )
    }
  }

  @Test
  func reducerActivatesSequenceZeroAndReplacesWithNewReporter() throws {
    let binding = Binding()
    let firstReporter = try SSHRemoteCWDReporterInstanceID("first")
    let secondReporter = try SSHRemoteCWDReporterInstanceID("second")
    let first = binding.event(reporter: firstReporter, sequence: 0, path: "/one")
    let accepted = SSHRemoteCWDReducer.reduce(nil, event: first)

    #expect(accepted.disposition == .accepted)
    #expect(accepted.state?.activeReporterInstanceID == firstReporter)
    #expect(accepted.state?.snapshot?.location.path == "/one")

    let replacement = SSHRemoteCWDReducer.reduce(
      accepted.state,
      event: binding.event(reporter: secondReporter, sequence: 0, path: "/two")
    )
    #expect(replacement.disposition == .accepted)
    #expect(replacement.state?.activeReporterInstanceID == secondReporter)
    #expect(replacement.state?.snapshot?.location.path == "/two")
  }

  @Test
  func reducerRejectsReplayAndInvalidNewReporterWithoutClearingNewerState() throws {
    let binding = Binding()
    let active = try SSHRemoteCWDReporterInstanceID("active")
    let other = try SSHRemoteCWDReporterInstanceID("other")
    let current = SSHRemoteCWDReducer.reduce(
      nil,
      event: binding.event(reporter: active, sequence: 0, path: "/current")
    ).state

    let replay = SSHRemoteCWDReducer.reduce(
      current,
      event: binding.event(reporter: active, sequence: 0, path: "/old")
    )
    #expect(replay.disposition == .rejected(.staleSequence))
    #expect(replay.state == current)

    let invalidReplacement = SSHRemoteCWDReducer.reduce(
      current,
      event: binding.event(reporter: other, sequence: 1, path: "/other")
    )
    #expect(invalidReplacement.disposition == .rejected(.sequenceMustStartAtZero))
    #expect(invalidReplacement.state == current)
  }

  @Test
  func retiredReporterCannotReplaceNewerActiveReporter() throws {
    let binding = Binding()
    let reporterA = try SSHRemoteCWDReporterInstanceID("reporter-a")
    let reporterB = try SSHRemoteCWDReporterInstanceID("reporter-b")
    let a = SSHRemoteCWDReducer.reduce(
      nil,
      event: binding.event(reporter: reporterA, sequence: 0, path: "/a")
    )
    let b = SSHRemoteCWDReducer.reduce(
      a.state,
      event: binding.event(reporter: reporterB, sequence: 0, path: "/b")
    )

    let replay = SSHRemoteCWDReducer.reduce(
      b.state,
      event: binding.event(reporter: reporterA, sequence: 0, path: "/replayed-a")
    )

    #expect(replay.disposition == .rejected(.retiredReporter))
    #expect(replay.state == b.state)
    #expect(replay.state?.snapshot?.location.path == "/b")
  }

  @Test
  func reporterRetirementHistoryIsBoundedAndFailsClosed() throws {
    let binding = Binding()
    var reduction = SSHRemoteCWDReducer.reduce(
      nil,
      event: binding.event(
        reporter: try SSHRemoteCWDReporterInstanceID("reporter-0"),
        sequence: 0,
        path: "/0"
      )
    )
    for index in 1...SSHRemoteCWDReducer.maximumRetiredReporterInstances {
      reduction = SSHRemoteCWDReducer.reduce(
        reduction.state,
        event: binding.event(
          reporter: try SSHRemoteCWDReporterInstanceID("reporter-\(index)"),
          sequence: 0,
          path: "/\(index)"
        )
      )
      #expect(reduction.disposition == .accepted)
    }
    let fullState = reduction.state

    let exhausted = SSHRemoteCWDReducer.reduce(
      fullState,
      event: binding.event(
        reporter: try SSHRemoteCWDReporterInstanceID("reporter-overflow"),
        sequence: 0,
        path: ""
      )
    )

    #expect(exhausted.disposition == .rejected(.reporterHistoryExhausted))
    #expect(exhausted.state?.activeReporterInstanceID == fullState?.activeReporterInstanceID)
    #expect(exhausted.state?.snapshot == nil)
    #expect(
      exhausted.state?.retiredReporterInstanceIDs.count
        == SSHRemoteCWDReducer.maximumRetiredReporterInstances
    )
  }

  @Test
  func newerInvalidPathFromActiveReporterClearsOnlyCurrentCWD() throws {
    let binding = Binding()
    let reporter = try SSHRemoteCWDReporterInstanceID("active")
    let current = SSHRemoteCWDReducer.reduce(
      nil,
      event: binding.event(reporter: reporter, sequence: 0, path: "/current")
    ).state

    let invalid = SSHRemoteCWDReducer.reduce(
      current,
      event: binding.event(reporter: reporter, sequence: 1, path: "relative")
    )
    #expect(invalid.disposition == .rejected(.invalidPath))
    #expect(invalid.state?.activeReporterInstanceID == reporter)
    #expect(invalid.state?.lastReportSequence == 1)
    #expect(invalid.state?.snapshot == nil)

    let staleUnauthenticated = SSHRemoteCWDReducer.reduce(
      current,
      event: binding.event(
        reporter: reporter,
        sequence: 2,
        path: "relative",
        authentication: .unauthenticatedOrStale
      )
    )
    #expect(staleUnauthenticated.disposition == .rejected(.unauthenticatedOrStale))
    #expect(staleUnauthenticated.state == current)
  }

  @Test
  func snapshotBindsRuntimeAndDerivesTrustedAuthorityFromLaunchIdentity() throws {
    let manual = Binding(identity: .manual(SSHHostIntent(rawHost: "prod-alias")))
    let manualSnapshot = SSHRemoteCWDReducer.reduce(
      nil,
      event: manual.event(
        reporter: try SSHRemoteCWDReporterInstanceID("manual"),
        sequence: 0,
        path: "/srv"
      )
    ).state?.snapshot
    #expect(manualSnapshot?.paneContentID == manual.paneContentID)
    #expect(manualSnapshot?.processGeneration == manual.processGeneration)
    #expect(manualSnapshot?.capabilityConnectionGeneration == manual.capabilityGeneration)
    #expect(manualSnapshot?.remoteCapabilitySessionID == manual.sessionID)
    #expect(manualSnapshot?.reporterInstanceID.rawValue == "manual")
    #expect(manualSnapshot?.reportSequence == 0)
    #expect(
      manualSnapshot?.location
        == RemoteLocation(
          authority: "prod-alias", path: "/srv", trust: .reported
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
    let profileSnapshot = SSHRemoteCWDReducer.reduce(
      nil,
      event: profileBinding.event(
        reporter: try SSHRemoteCWDReporterInstanceID("profile"),
        sequence: 0,
        path: "/home/deploy"
      )
    ).state?.snapshot
    #expect(profileSnapshot?.location.authority == "deploy@prod.example.com:2222")
    #expect(profileSnapshot?.location.trust == .reported)
  }

  private struct Binding {
    let paneContentID: PaneContentID = "pane-1"
    let processGeneration = SSHProcessGeneration()
    let capabilityGeneration = SSHCapabilityConnectionGeneration()
    let sessionID = "session-1"
    let identity: SSHPaneLaunchIdentity

    init(identity: SSHPaneLaunchIdentity = .manual(SSHHostIntent(rawHost: "prod"))) {
      self.identity = identity
    }

    func event(
      reporter: SSHRemoteCWDReporterInstanceID,
      sequence: UInt64,
      path: String,
      authentication: SSHRemoteCWDReportAuthentication = .authenticated
    ) -> SSHRemoteCWDReducerEvent {
      SSHRemoteCWDReducerEvent(
        authentication: authentication,
        report: SSHRemoteCWDReportInput(
          reporterInstanceID: reporter,
          reportSequence: sequence,
          shell: .zsh,
          path: path
        ),
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        capabilityConnectionGeneration: capabilityGeneration,
        remoteCapabilitySessionID: sessionID,
        launchIdentity: identity
      )
    }
  }
}
