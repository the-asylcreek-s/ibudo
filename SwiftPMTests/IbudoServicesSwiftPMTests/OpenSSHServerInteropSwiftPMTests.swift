import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("Owner OpenSSH import interoperability")
struct OpenSSHServerInteropSwiftPMTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_SSH_IMPORT_FIXTURE"] != nil))
  func exportNativePreviews() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IBUDO_SSH_IMPORT_FIXTURE"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try #require(
      !FileManager.default.fileExists(atPath: directory.path),
      "Choose a fresh IBUDO_SSH_IMPORT_FIXTURE directory.")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    struct Fixture: Encodable {
      let root: String
      let preview: SSHImportPreview
    }
    var fixtures: [String: Fixture] = [:]
    let configs: [String: String] = [
      "hardlink_cycle": "Include linked.conf\nHost good\n",
      "symlink_cycle": "Include linked.conf\nHost good\n",
      "external_include": "Include ../external.conf\nHost final\n",
      "depth_limit": "Include depth/1.conf\nHost independent\n",
      "occurrence_limit": String(repeating: "Include empty.conf\n", count: 256)
        + "Host independent\n",
      "glob_limit": "Include many/*.conf\nHost independent\n",
      "outcome_limit": (0..<257).map { "Host host\($0)\n" }.joined(),
      "hostname_byte_limit": "Host oversized\n HostName h"
        + String(repeating: "\u{301}", count: 2_500) + "\nHost after\n",
      "username_byte_limit": "Host oversized\n User u" + String(repeating: "\u{301}", count: 600)
        + "\nHost after\n",
      "accepted":
        "Host prod\n HostName prod.example.com\n User deploy\n Port 2222\n IdentityFile ~/.ssh/key\n IdentitiesOnly yes\n AddKeysToAgent confirm\n SetEnv A=one B=two\n",
      "quoted":
        "hOsT quoted\n HoStNaMe \"example.com\" # comment\n SetEnv MESSAGE=\"hello world\" HASH=foo\\#bar\n",
      "equals": "Host=prod\n HostName = server\n Port=2222\n IdentityFile = key\n",
      "empty_equals": "Host prod\n User=\nHost next\n HostName next\n",
      "malformed_host": "Host before\nHost \"unfinished\nHost after\n",
      "trailing_escape": "Host bad\\\nHost good\n",
      "global": "User global\nHost one\nHost two\n",
      "match": "Match all\n User restricted\nHost independent\n",
      "unsupported_selector": "Host *.example\n User deploy\nHost dependent\n",
      "multiple_selectors": "Host first second\nHost dependent\n",
      "empty_selector": "Host\nHost good\n",
      "duplicate": "Host bad\n User a\n User b\nHost good\n",
      "additive":
        "Host good\n IdentityFile first\n IdentityFile second\n SetEnv A=one\n SetEnv B=two\n",
      "local_command":
        "Host warn\n PermitLocalCommand yes\n LocalCommand echo \"hello world\" && echo foo\\ bar # removed\n",
      "local_expansion":
        "Host bad\n PermitLocalCommand yes\n LocalCommand echo $HOME\nHost quoted\n PermitLocalCommand yes\n LocalCommand echo '$HOME'\n",
      "local_disabled": "Host bad\n LocalCommand echo hello\n",
      "proxy_command":
        "Host warn\n ProxyCommand tool --path \"some path\" %h\n ConnectTimeout 0\n StrictHostKeyChecking no\n UserKnownHostsFile /dev/null\n LogLevel ERROR\n",
      "both_commands":
        "Host warn\n PermitLocalCommand yes\n LocalCommand echo hello\n ProxyCommand nc %h %p\n",
      "host_key_verification":
        "Host no\n StrictHostKeyChecking no\nHost off\n sTrIcThOsTkEyChEcKiNg=\"OFF\"\nHost null\n uSeRkNoWnHoStSfIlE = \"/dev/null\"\nHost none\n UserKnownHostsFile NoNe\nHost good\n StrictHostKeyChecking accept-new\n UserKnownHostsFile ~/.ssh/known_hosts\n",
      "host_key_boolean_aliases_and_separated_equals": """
        Host strict
          StrictHostKeyChecking =TrUe
          Port =2222
          IdentityFile "=literal"
        Host permissive
          StrictHostKeyChecking FaLsE
        Host discarded
          UserKnownHostsFile =/dev/null
        """,
      "invalid_options":
        "Host bad\n Port 65536\n AddKeysToAgent invalid\n SetEnv BAD-NAME=x\n IdentityFile none\nHost good\n",
      "unicode": "Host café\n HostName héllo\n User deploy\n IdentityFile clé\n SetEnv TEXT=👩🏽‍💻\n",
      "crlf": "Host first\r\n HostName first.example\r\nHost second\r\n",
      "tabs": "\tHost\tfirst\n\tHostName\tfirst.example\n",
      "include_top": "Include parts/*.conf\nHost final\n",
      "include_host": "Host merged\n Include directives.conf\n Port 2222\nHost independent\n",
      "include_missing": "Include missing.conf\nHost good\n",
      "include_cycle": "Include config\nHost good\n",
      "include_nested_host": "Host rejected\n Include nested.conf\nHost next\n",
      "include_global": "Include global.conf\nHost dependent\n",
      "include_expansion": "Host bad\n Include $HOME/config\nHost good\n",
      "match_include": "Match all\n Include directives.conf\nHost independent\n",
      "repeated_include": "Include parts/a.conf parts/a.conf\n",
      "missing_root": "",
      "binary_root": "Host bad\0\n",
      "invalid_utf8": "",
      "directory_root": "",
    ]
    try Data("Host external\n User owner\n".utf8).write(
      to: directory.appendingPathComponent("external.conf"))
    for (name, text) in configs.sorted(by: { $0.key < $1.key }) {
      let folder = directory.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(
        at: folder.appendingPathComponent("parts"), withIntermediateDirectories: true)
      let root = folder.appendingPathComponent("config")
      if name == "directory_root" {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      } else if name != "missing_root" {
        try (name == "invalid_utf8" ? Data([0xFF]) : Data(text.utf8)).write(to: root)
      }
      for (file, content) in [
        "parts/a.conf": "Host alpha\n HostName alpha.example\n",
        "parts/b.conf": "Host beta\n User deploy\n",
        "directives.conf": "User deploy\n IdentityFile key\n SetEnv A=one\n",
        "nested.conf": "Host nested\n User deploy\n",
        "global.conf": "User global\n",
      ] {
        try Data(content.utf8).write(to: folder.appendingPathComponent(file))
      }
      if name == "hardlink_cycle" {
        try FileManager.default.linkItem(at: root, to: folder.appendingPathComponent("linked.conf"))
      }
      if name == "symlink_cycle" {
        try FileManager.default.createSymbolicLink(
          atPath: folder.appendingPathComponent("linked.conf").path, withDestinationPath: "config")
      }
      try Data().write(to: folder.appendingPathComponent("empty.conf"))
      if name == "depth_limit" {
        let depth = folder.appendingPathComponent("depth")
        try FileManager.default.createDirectory(at: depth, withIntermediateDirectories: true)
        for index in 1...17 {
          try Data("Include \(index + 1).conf\nHost depth\(index)\n".utf8).write(
            to: depth.appendingPathComponent("\(index).conf"))
        }
      }
      if name == "glob_limit" {
        let many = folder.appendingPathComponent("many")
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<257 {
          try Data("Host glob\(index)\n".utf8).write(
            to: many.appendingPathComponent("\(index).conf"))
        }
      }
      fixtures[name] = Fixture(
        root: root.path, preview: await OpenSSHConfigImporter().preview(rootURL: root))
    }
    try JSONEncoder().encode(fixtures).write(to: directory.appendingPathComponent("previews.json"))
    #expect(fixtures.count == configs.count)
  }
}
