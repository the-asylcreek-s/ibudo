import Darwin
import Foundation
import Security

/// Uses the full kernel audit token, the installed helper's designated requirement,
/// and one of its canonical executable paths (see `verify`). A forwarded socket identifies the forwarder.
enum SSHProtectedOwnerPeer {
  /// `stateDirectory` is the server's `--state-dir`. A team-signed server runs from its per-user
  /// install, `<state dir>-versions/<code directory hash>/<bundle>` (TerminalServer server_install.go),
  /// so that location is canonical too.
  static func verify(descriptor: Int32, expectedBundle: URL, stateDirectory: URL) -> Bool {
    var token = [UInt32](repeating: 0, count: 8)
    var size = socklen_t(token.count * MemoryLayout<UInt32>.size)
    let status = token.withUnsafeMutableBytes {
      getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, $0.baseAddress, &size)
    }
    guard status == 0, size == 32 else { return false }
    let audit = token.withUnsafeBytes { Data($0) }
    let attributes = [kSecGuestAttributeAudit: audit] as CFDictionary
    var actual: SecCode?
    var expected: SecStaticCode?
    var requirement: SecRequirement?
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &actual) == errSecSuccess,
      let actual,
      SecStaticCodeCreateWithPath(expectedBundle as CFURL, [], &expected) == errSecSuccess,
      let expected,
      SecStaticCodeCheckValidity(
        expected, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSDoNotValidateResources), nil)
        == errSecSuccess,
      SecCodeCopyDesignatedRequirement(expected, [], &requirement) == errSecSuccess,
      let requirement,
      SecCodeCheckValidity(actual, [], requirement) == errSecSuccess
    else { return false }
    var actualStatic: SecStaticCode?
    guard SecCodeCopyStaticCode(actual, [], &actualStatic) == errSecSuccess, let actualStatic else {
      return false
    }
    var actualInfo: CFDictionary?
    var expectedInfo: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        actualStatic, SecCSFlags(rawValue: kSecCSSigningInformation), &actualInfo) == errSecSuccess,
      SecCodeCopySigningInformation(
        expected, SecCSFlags(rawValue: kSecCSSigningInformation), &expectedInfo) == errSecSuccess,
      let actualInfo = actualInfo as? [String: Any],
      let actualURL = actualInfo[kSecCodeInfoMainExecutable as String] as? URL,
      let expectedURL = (expectedInfo as? [String: Any])?[kSecCodeInfoMainExecutable as String]
        as? URL
    else { return false }
    let actualPath = canonicalPath(actualURL)
    if actualPath == canonicalPath(expectedURL) { return true }
    guard let hash = actualInfo[kSecCodeInfoUnique as String] as? Data else { return false }
    return actualPath
      == canonicalPath(
        installedExecutable(
          expectedBundle: expectedBundle, expectedExecutable: expectedURL,
          stateDirectory: stateDirectory, codeDirectoryHash: hash))
  }

  static func installedExecutable(
    expectedBundle: URL, expectedExecutable: URL, stateDirectory: URL, codeDirectoryHash: Data
  ) -> URL {
    let stateDirectory = stateDirectory.standardizedFileURL
    return stateDirectory.deletingLastPathComponent()
      .appendingPathComponent(stateDirectory.lastPathComponent + "-versions", isDirectory: true)
      .appendingPathComponent(
        codeDirectoryHash.map { String(format: "%02x", $0) }.joined(), isDirectory: true
      )
      .appendingPathComponent(expectedBundle.lastPathComponent, isDirectory: true)
      .appendingPathComponent("Contents/MacOS", isDirectory: true)
      .appendingPathComponent(expectedExecutable.lastPathComponent)
  }

  private static func canonicalPath(_ url: URL) -> URL {
    url.resolvingSymlinksInPath().standardizedFileURL
  }
}
