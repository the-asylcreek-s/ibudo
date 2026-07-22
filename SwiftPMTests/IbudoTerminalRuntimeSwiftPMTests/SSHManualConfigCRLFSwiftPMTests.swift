import Foundation
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSH manual config CRLF parity")
struct SSHManualConfigCRLFSwiftPMTests {
  @Test func includeOptionalEqualsCRLFRetainsLiveAndFrozenParity() throws {
    let fixture = try ConfigFixture()
    let included = try fixture.write("crlf-included.conf", "Host target\r\n  Port 2244\r\n")
    let root = try fixture.write(
      "crlf-root.conf",
      "Include = \(included.path)\r\nHost target\r\n  User stable-user\r\n"
    )
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }

    let live = try openSSHEffectiveConfig(
      config: root, host: "target", environment: fixture.environment)
    let frozen = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    #expect(effectiveFields(frozen) == effectiveFields(live))
    #expect(effectiveFields(frozen)["port"] == "2244")
  }

  @Test func matchExecCRLFIsRefusedBeforeSideEffect() throws {
    let fixture = try ConfigFixture()
    let safeLF = try fixture.write(
      "crlf-exec-native-lf.conf",
      "Match exec \"/usr/bin/false\"\n  Port 2245\n"
    )
    let safeCRLF = try fixture.write(
      "crlf-exec-native-crlf.conf",
      "Match exec \"/usr/bin/false\"\r\n  Port 2245\r\n"
    )
    let lfOutput = try openSSHEffectiveConfig(
      config: safeLF, host: "target", environment: fixture.environment)
    let crlfOutput = try openSSHEffectiveConfig(
      config: safeCRLF, host: "target", environment: fixture.environment)
    #expect(effectiveFields(crlfOutput) == effectiveFields(lfOutput))
    #expect(throws: SSHManualConfigGraphError.unsupportedMatchExec) {
      try fixture.capture(safeLF)
    }
    #expect(throws: SSHManualConfigGraphError.unsupportedMatchExec) {
      try fixture.capture(safeCRLF)
    }

    let marker = fixture.root.appendingPathComponent("crlf-exec-ran")
    let root = try fixture.write(
      "crlf-exec.conf",
      "Match exec\r\nMatch=exec \"touch \(marker.path)\"\r\n"
    )

    #expect(throws: SSHManualConfigGraphError.unsupportedMatchExec) {
      try fixture.capture(root)
    }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func dynamicMatchCRLFMatchesNativeLineBoundaryAndIsRefused() throws {
    let fixture = try ConfigFixture()
    for (index, match) in [
      "canonical", "localnetwork 127.0.0.0/8", "command scp",
    ].enumerated() {
      let lf = try fixture.write("dynamic-\(index)-lf.conf", "Match \(match)\n")
      let crlf = try fixture.write("dynamic-\(index)-crlf.conf", "Match \(match)\r\n")
      let lfOutput = try openSSHEffectiveConfig(
        config: lf, host: "target", environment: fixture.environment)
      let crlfOutput = try openSSHEffectiveConfig(
        config: crlf, host: "target", environment: fixture.environment)
      #expect(effectiveFields(crlfOutput) == effectiveFields(lfOutput))
      #expect(throws: SSHManualConfigGraphError.unsupportedDynamicMatch) {
        try fixture.capture(crlf)
      }
    }
  }
}
