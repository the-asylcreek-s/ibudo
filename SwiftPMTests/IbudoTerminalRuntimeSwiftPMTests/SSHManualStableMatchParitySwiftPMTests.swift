import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSH manual stable Match native parity")
struct SSHManualStableMatchParitySwiftPMTests {
  @Test func systemConfigAppliesAfterNonmatchingUserScope() throws {
    for (index, userTail) in [
      "Host other\n  Port 2298\n",
      "Match host other\n  Port 2299\n",
    ].enumerated() {
      let fixture = try ConfigFixture()
      let user = try fixture.write("user-\(index).conf", userTail)
      let system = try fixture.write(
        "system-\(index).conf",
        "HostName system.example\nUser system-user\nPort 2244\n"
      )
      let snapshot = try SSHManualConfigGraphSnapshot.capture(
        userConfigURL: user,
        systemConfigURL: system,
        environment: fixture.environment,
        hostIntent: SSHHostIntent(rawHost: "target"),
        temporaryDirectoryURL: fixture.snapshots
      )
      defer { try? snapshot.cleanup() }
      let nativeRoot = try fixture.write(
        "native-\(index).conf",
        "Include \(user.path)\nHost *\nInclude \(system.path)\n"
      )

      let native = try openSSHEffectiveConfig(
        config: nativeRoot, host: "target", environment: fixture.environment)
      let frozen = try openSSHEffectiveConfig(
        config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
      let frozenRoot = try String(contentsOf: snapshot.rootConfigURL, encoding: .utf8)
      let nativeFields = effectiveFields(native)
      #expect(frozenRoot.contains("\nHost *\nInclude "))
      #expect(nativeFields["hostname"] == "system.example")
      #expect(nativeFields["user"] == "system-user")
      #expect(nativeFields["port"] == "2244")
      #expect(effectiveFields(frozen) == nativeFields)
    }
  }

  @Test func everyActivatableStableCriterionMatchesLiveAndFrozenNativeEvaluation() throws {
    let cases = [
      (name: "all", setup: "", criterion: "all"),
      (name: "final", setup: "", criterion: "final"),
      (name: "host", setup: "", criterion: "host target"),
      (name: "originalhost", setup: "", criterion: "originalhost target"),
      (name: "user", setup: "User stable-user\n", criterion: "user stable-user"),
      (name: "localuser", setup: "", criterion: "localuser \(NSUserName())"),
    ]

    for (index, matchCase) in cases.enumerated() {
      let fixture = try ConfigFixture()
      let port = 2_200 + index
      let root = try fixture.write(
        "stable-\(matchCase.name).conf",
        "CanonicalizeHostname no\n\(matchCase.setup)Match \(matchCase.criterion)\n  Port \(port)\n"
      )
      let snapshot = try fixture.capture(root)
      defer { try? snapshot.cleanup() }

      let live = try openSSHEffectiveConfig(
        config: root, host: "target", environment: fixture.environment)
      let frozen = try openSSHEffectiveConfig(
        config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
      let liveFields = effectiveFields(live)
      let frozenFields = effectiveFields(frozen)
      #expect(liveFields["port"] == String(port), "\(matchCase.name) did not activate")
      #expect(frozenFields == liveFields, "\(matchCase.name) lost native parity")
    }
  }

  @Test func taggedWithoutLaunchTagRetainsFalseNonmatchingNativeParity() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write(
      "stable-tagged-unset.conf",
      "CanonicalizeHostname no\nMatch tagged ibudo-unset-tag\n  Port 2299\n"
    )
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }

    let live = try openSSHEffectiveConfig(
      config: root, host: "target", environment: fixture.environment)
    let frozen = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    let liveFields = effectiveFields(live)
    let frozenFields = effectiveFields(frozen)
    #expect(liveFields["port"] == "22")
    #expect(frozenFields == liveFields)
  }
}
