import Darwin
import Foundation
import Security

/// Uses the full kernel audit token, the installed helper's designated requirement,
/// and its canonical executable path. A forwarded socket identifies the forwarder.
enum SSHProtectedOwnerPeer {
  static func verify(descriptor: Int32, expectedBundle: URL) -> Bool {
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
      let actualURL = (actualInfo as? [String: Any])?[kSecCodeInfoMainExecutable as String] as? URL,
      let expectedURL = (expectedInfo as? [String: Any])?[kSecCodeInfoMainExecutable as String]
        as? URL
    else { return false }
    return actualURL.resolvingSymlinksInPath().standardizedFileURL
      == expectedURL.resolvingSymlinksInPath().standardizedFileURL
  }
}
