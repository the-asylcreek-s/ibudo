import Foundation
import Testing

@testable import IbudoCore
@testable import IbudoServices

@Suite struct OpenSSHConfigImporterSwiftPMTests {
  @Test func importsAcceptedHostBlock() async throws {
    try await withFixture("""
      Host prod
        HostName prod.example.com
        User deploy
        Port 2222
        IdentityFile ~/.ssh/prod
        IdentitiesOnly yes
        AddKeysToAgent confirm
        SetEnv FOO=bar MODE=prod
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let profile = try #require(preview.outcomes.accepted.first)
      #expect(profile.displayName == "prod")
      #expect(profile.address == "prod.example.com")
      #expect(profile.username == "deploy")
      #expect(profile.port == 2222)
      #expect(profile.identityFileReferences.map(\.path) == ["~/.ssh/prod"])
      #expect(profile.supportedOptions.setEnv.map { "\($0.name)=\($0.value)" } == ["FOO=bar", "MODE=prod"])
    }
  }

  @Test func warnsForExplicitlyEnabledLocalCommand() async throws {
    try await withFixture("""
      Host tunnel
        PermitLocalCommand yes
        LocalCommand notify ready
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let warning = try #require(preview.outcomes.warned.first)
      #expect(warning.profile.supportedOptions.localCommand == "notify ready")
      #expect(warning.reasonCodes == [.localCommandExecution])
      #expect(!warning.selectedByDefault)
    }
  }

  @Test func warnsForLiteralProxyCommandAndImportsBoundedTransportOptions() async throws {
    try await withFixture("""
      Host workspace.coder
        ProxyCommand /opt/homebrew/bin/coder --global-config "/Users/me/Library/Application Support/coderv2" ssh --stdio %h
        ConnectTimeout 0
        StrictHostKeyChecking no
        UserKnownHostsFile /dev/null
        LogLevel ERROR
      Host good
        HostName good.example.com
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let warned = try #require(preview.outcomes.warned.first)
      let options = warned.profile.supportedOptions
      #expect(options.proxyCommand?.contains("\"/Users/me/Library/Application Support/coderv2\"") == true)
      #expect(options.connectTimeout == 0)
      #expect(options.strictHostKeyChecking == .no)
      #expect(options.userKnownHostsFile == "/dev/null")
      #expect(options.logLevel == .error)
      #expect(warned.reasonCodes == [.proxyCommandExecution, .weakenedHostKeyVerification])
      #expect(!warned.selectedByDefault)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["good"])
    }
  }

  @Test(arguments: [
    "StrictHostKeyChecking no",
    "sTrIcThOsTkEyChEcKiNg=\"OFF\"",
    "uSeRkNoWnHoStSfIlE = \"/dev/null\"",
    "UserKnownHostsFile NoNe",
  ])
  func warnsForWeakenedHostKeyVerification(_ directive: String) async throws {
    try await withFixture("""
      Host weak
        \(directive)
      Host good
        StrictHostKeyChecking accept-new
        UserKnownHostsFile ~/.ssh/known_hosts
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let warned = try #require(preview.outcomes.warned.first)
      #expect(warned.profile.displayName == "weak")
      #expect(warned.reasonCodes == [.weakenedHostKeyVerification])
      #expect(!warned.selectedByDefault)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["good"])
    }
  }

  @Test func importsHostKeyBooleanAliasesAndSeparatedEquals() async throws {
    try await withFixture("""
      Host strict
        StrictHostKeyChecking =TrUe
        Port =2222
        IdentityFile "=literal"
      Host permissive
        StrictHostKeyChecking FaLsE
      Host discarded
        UserKnownHostsFile =/dev/null
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let strict = try #require(preview.outcomes.accepted.first)
      #expect(strict.displayName == "strict")
      #expect(strict.supportedOptions.strictHostKeyChecking == .yes)
      #expect(strict.port == 2222)
      #expect(strict.identityFileReferences.map(\.path) == ["=literal"])

      let permissive = try #require(preview.outcomes.warned.first)
      #expect(permissive.profile.displayName == "permissive")
      #expect(permissive.profile.supportedOptions.strictHostKeyChecking == .no)
      let discarded = try #require(preview.outcomes.warned.last)
      #expect(discarded.profile.displayName == "discarded")
      #expect(discarded.profile.supportedOptions.userKnownHostsFile == "/dev/null")
      #expect(preview.outcomes.warned.count == 2)
      for warning in preview.outcomes.warned {
        #expect(warning.reasonCodes == [.weakenedHostKeyVerification])
        #expect(!warning.selectedByDefault)
      }
      #expect(preview.outcomes.rejected.isEmpty)
    }
  }

  @Test func evaluatesRelativeIncludeInsideHostOccurrence() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let include = directory.appendingPathComponent("parts.conf")
    try Data("  User deploy\n  IdentityFile key\n".utf8).write(to: include)
    try Data("Host included\n  Include parts.conf\n".utf8).write(to: root)

    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    let profile = try #require(preview.outcomes.accepted.first)
    #expect(profile.username == "deploy")
    #expect(profile.identityFileReferences.map(\.path) == ["key"])
    #expect(profile.sourceProvenance?.contributingSpans.map(\.sourceID) == [include.standardizedFileURL.path, include.standardizedFileURL.path])
  }

  @Test func tokenizesCaseInsensitiveQuotedEscapedAndCommentedValues() async throws {
    try await withFixture("""
      hOsT quoted
        HoStNaMe "quoted.example.com" # ignored
        UsEr deploy
        SetEnv MESSAGE="hello world" HASH=foo\\#bar
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let profile = try #require(preview.outcomes.accepted.first)
      #expect(profile.address == "quoted.example.com")
      #expect(profile.username == "deploy")
      #expect(profile.supportedOptions.setEnv.map { "\($0.name)=\($0.value)" } == ["MESSAGE=hello world", "HASH=foo#bar"])
    }
  }

  @Test func preservesLiteralLocalCommandTextAndRejectsExpansions() async throws {
    try await withFixture("""
      Host quoted
        PermitLocalCommand yes
        LocalCommand echo "hello world" && echo foo\\ bar # removed
      Host dollar
        PermitLocalCommand yes
        LocalCommand echo $HOME
      Host percent
        PermitLocalCommand yes
        LocalCommand echo %h
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.warned.first?.profile.supportedOptions.localCommand == "echo \"hello world\" && echo foo\\ bar")
      #expect(preview.outcomes.rejected.count == 2)
    }
  }

  @Test(arguments: ["FOO=$HOME", "FOO=${HOME}", "FOO=%h"])
  func rejectsSetEnvExpansionValues(_ assignment: String) async throws {
    try await withFixture("Host invalid\n SetEnv \(assignment)\nHost valid\n SetEnv FIRST=one SECOND=two\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.accepted.first?.supportedOptions.setEnv.map { "\($0.name)=\($0.value)" } == ["FIRST=one", "SECOND=two"])
    }
  }

  @Test func acceptsBoundaryPortsAddKeysValuesAndStandalonePermitNo() async throws {
    try await withFixture("""
      Host low
        Port 1
        AddKeysToAgent yes
        PermitLocalCommand no
      Host high
        Port 65535
        AddKeysToAgent no
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.accepted.map(\.port) == [1, 65535])
      #expect(preview.outcomes.accepted.map(\.supportedOptions.addKeysToAgent) == [.yes, .no])
      #expect(preview.outcomes.accepted.first?.supportedOptions.permitLocalCommand == .no)
    }
  }

  @Test func rejectsAmbiguousSelectorsDuplicatesMatchAndLaterDependentHost() async throws {
    try await withFixture("""
      Host *.example !blocked
        User deploy
      Host duplicate
        Port 22
        Port 23
      Match all
        User global
      Host sound
        IdentitiesOnly no
        AddKeysToAgent ask
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 3)
      #expect(preview.outcomes.accepted.isEmpty)
    }
  }

  @Test func missingRootIsEmptyButDirectoryRootFails() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let missing = await OpenSSHConfigImporter().preview(rootURL: directory.appendingPathComponent("missing"))
    #expect(missing.outcomes.isEmpty)
    #expect(missing.rootFailure == nil)
    let unsafe = await OpenSSHConfigImporter().preview(rootURL: directory)
    #expect(unsafe.outcomes.isEmpty)
    #expect(unsafe.rootFailure == .invalidRoot)
  }

  @Test func missingIncludeRejectsDependentHostAndPreservesIndependentHost() async throws {
    try await withFixture("""
      Host dependent
        Include absent.conf
      Host independent
        HostName independent.example.com
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["independent"])
    }
  }

  @Test func rejectsRuntimeExpansionsWithoutReadingIdentityFiles() async throws {
    try await withFixture("""
      Host bad-address
        HostName %h.example.com
      Host bad-key
        IdentityFile ${HOME}/.ssh/id
      Host retained-tilde
        IdentityFile ~/does-not-need-to-exist
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 2)
      #expect(preview.outcomes.accepted.first?.identityFileReferences.map(\.path) == ["~/does-not-need-to-exist"])
    }
  }

  @Test func discoversHostsFromLexicallyOrderedTopLevelGlobIncludes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let parts = directory.appendingPathComponent("parts")
    try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
    try Data("Host second\n  HostName second.example.com\n".utf8).write(to: parts.appendingPathComponent("20.conf"))
    try Data("Host first\n  HostName first.example.com\n".utf8).write(to: parts.appendingPathComponent("10.conf"))
    let root = directory.appendingPathComponent("config")
    try Data("Include parts/*.conf\n".utf8).write(to: root)

    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.accepted.map(\.displayName) == ["first", "second"])
  }

  @Test func expandsWildcardDirectoryComponentsInLexicalOrder() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for path in ["groups/z/20.conf", "groups/a/10.conf", "groups/a/30.conf"] {
      let url = directory.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let name = url.deletingPathExtension().lastPathComponent + url.deletingLastPathComponent().lastPathComponent
      try Data("Host \(name)\n HostName \(name).example.com\n".utf8).write(to: url)
    }
    let root = directory.appendingPathComponent("config")
    try Data("Include groups/*/*.conf\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.accepted.map(\.displayName) == ["10a", "30a", "20z"])
  }

  @Test func expandsTildeWildcardDirectoryComponents() async throws {
    let homeRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ibudo-glob-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: homeRoot) }
    let include = homeRoot.appendingPathComponent("group/part/options.conf")
    try FileManager.default.createDirectory(at: include.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("IdentityFile tilde-glob\n".utf8).write(to: include)
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    try Data("Host tilde-glob\n Include ~/\(homeRoot.lastPathComponent)/*/*/*.conf\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.accepted.first?.identityFileReferences.map(\.path) == ["tilde-glob"])
  }

  @Test func includeContributesInOccurrenceOrderWithoutEndingHostBlock() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let include = directory.appendingPathComponent("middle.conf")
    try Data("IdentityFile middle\nSetEnv MIDDLE=yes\n".utf8).write(to: include)
    try Data("Host ordered\n IdentityFile before\n Include middle.conf\n IdentityFile after\n".utf8).write(to: root)

    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    let profile = try #require(preview.outcomes.accepted.first)
    #expect(profile.identityFileReferences.map(\.path) == ["before", "middle", "after"])
    #expect(profile.sourceProvenance?.contributingSpans.map(\.sourceID) == [root.path, include.path, include.path, root.path])
  }

  @Test func repeatedPhysicalFileOccurrencesRemainDistinctAndDeterministic() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let shared = directory.appendingPathComponent("shared.conf")
    try Data("Host shared\n HostName shared.example.com\n".utf8).write(to: shared)
    try Data("Include shared.conf\nInclude shared.conf\n".utf8).write(to: root)

    let first = await OpenSSHConfigImporter().preview(rootURL: root)
    let second = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(first == second)
    #expect(first.rootFailure == nil)
    #expect(first.outcomes.accepted.count == 2)
    #expect(Set(first.outcomes.accepted.map(\.id)).count == 2)
  }

  @Test func cancellationPublishesNoPartialPreview() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let data = Data((String(repeating: "# padding\n", count: 200_000) + "Host late\n HostName late.example.com\n").utf8)
    try data.write(to: root)

    let task = Task { await OpenSSHConfigImporter().preview(rootURL: root) }
    task.cancel()
    let preview = await task.value
    #expect(preview == (try SSHImportPreview()))
    #expect(try Data(contentsOf: root) == data)
  }

  @Test(arguments: [
    "HostName value extra", "HostName %h", "User value extra", "User ${USER}", "User $USER",
    "Port 0", "Port 65536", "Port nope", "IdentityFile none", "IdentityFile %d/key",
    "IdentityFile ${HOME}/key", "IdentityFile $HOME/key", "IdentityFile one two", "IdentitiesOnly maybe",
    "AddKeysToAgent 1h", "AddKeysToAgent yes extra", "SetEnv 1BAD=value",
    "SetEnv MISSING", "LocalCommand echo unsafe", "PermitLocalCommand no\n LocalCommand echo unsafe",
  ])
  func rejectsInvalidValueWithoutLosingNeighbor(_ invalidDirective: String) async throws {
    try await withFixture("""
      Host invalid
        \(invalidDirective)
      Host neighbor
        HostName neighbor.example.com
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test func enforcesExactActiveIncludeDepthBoundary() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 1...16 {
      let contents = index == 16 ? "IdentityFile depth-16\n" : "Include \(index + 1).conf\n"
      try Data(contents.utf8).write(to: directory.appendingPathComponent("\(index).conf"))
    }
    let root = directory.appendingPathComponent("config")
    try Data("Host depth\n Include 1.conf\n".utf8).write(to: root)

    let exceeded = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(exceeded.outcomes.rejected.count == 1)
    try Data("IdentityFile depth-15\n".utf8).write(to: directory.appendingPathComponent("15.conf"))
    let boundary = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(boundary.outcomes.accepted.first?.identityFileReferences.map(\.path) == ["depth-15"])
  }

  @Test func enforcesExactOccurrenceAndDistinctFileBoundary() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 1...256 {
      try Data("SetEnv V\(index)=x\n".utf8).write(to: directory.appendingPathComponent("\(index).conf"))
    }
    let root = directory.appendingPathComponent("config")
    let includes255 = (1...255).map { " Include \($0).conf" }.joined(separator: "\n")
    try Data("Host bounded\n\(includes255)\n".utf8).write(to: root)
    let boundary = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(boundary.outcomes.accepted.first?.supportedOptions.setEnv.count == 255)

    try Data("Host exceeded\n\((1...256).map { " Include \($0).conf" }.joined(separator: "\n"))\n".utf8).write(to: root)
    let exceeded = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(exceeded.outcomes.rejected.count == 1)
    #expect(exceeded.outcomes.accepted.isEmpty)
  }

  @Test func enforcesPerFileByteBoundaryAndClassifiesBinarySources() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let prefix = Data("Host exact\n HostName exact.example.com\n#".utf8)
    var exact = prefix
    exact.append(Data(repeating: 97, count: SSHImportLimits.maxBytesPerFile - prefix.count))
    try exact.write(to: root)
    #expect((await OpenSSHConfigImporter().preview(rootURL: root)).outcomes.accepted.count == 1)

    exact.append(0x61)
    try exact.write(to: root)
    let oversized = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(oversized.rootFailure == .resourceLimitExceeded)
    #expect(oversized.outcomes.isEmpty)
    #expect(try Data(contentsOf: root) == exact)

    let binaryData = Data([0x48, 0x6f, 0x73, 0x74, 0, 0xff])
    try binaryData.write(to: root)
    let binary = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(binary.rootFailure == .invalidRoot)
    #expect(binary.outcomes.isEmpty)
    #expect(try Data(contentsOf: root) == binaryData)
  }

  @Test func includedFileFailuresRejectOnlyDependentHostAndNeverMutateBytes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let include = directory.appendingPathComponent("included.conf")
    try Data("Host dependent\n Include included.conf\nHost independent\n HostName independent.example.com\nHost warned\n PermitLocalCommand yes\n LocalCommand notify\n".utf8).write(to: root)
    let rootBefore = try Data(contentsOf: root)

    try Data([0xff, 0]).write(to: include)
    let binaryBefore = try Data(contentsOf: include)
    let binary = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(binary.outcomes.rejected.count == 1)
    #expect(binary.outcomes.accepted.map(\.displayName) == ["independent"])
    #expect(binary.outcomes.warned.map(\.profile.displayName) == ["warned"])
    #expect(try Data(contentsOf: root) == rootBefore)
    #expect(try Data(contentsOf: include) == binaryBefore)

    try Data(repeating: 65, count: SSHImportLimits.maxBytesPerFile + 1).write(to: include)
    let oversizedBefore = try Data(contentsOf: include)
    let oversized = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(oversized.outcomes.rejected.count == 1)
    #expect(oversized.outcomes.accepted.map(\.displayName) == ["independent"])
    #expect(oversized.outcomes.warned.map(\.profile.displayName) == ["warned"])
    #expect(try Data(contentsOf: include) == oversizedBefore)
  }

  @Test func evaluatedByteLimitChargesEveryCachedOccurrence() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let include = directory.appendingPathComponent("shared.conf")
    var rootText = "Host bytes\n" + String(repeating: " Include shared.conf\n", count: 8)
    rootText += "#" + String(repeating: "p", count: (8 - ((rootText.utf8.count + 1) % 8)) % 8)
    let includeSize = (SSHImportLimits.maxEvaluatedBytes - rootText.utf8.count) / 8
    var includeData = Data("IdentityFile cached\n#".utf8)
    includeData.append(Data(repeating: 97, count: includeSize - includeData.count))
    try includeData.write(to: include)
    try Data(rootText.utf8).write(to: root)

    let boundary = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(boundary.outcomes.accepted.first?.identityFileReferences.count == 8)
    try Data((rootText + "\n Include shared.conf\n").utf8).write(to: root)
    let exceeded = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(exceeded.outcomes.rejected.first?.reasonCodes == [.resourceLimitExceeded])
    #expect(exceeded.outcomes.accepted.isEmpty)
  }

  @Test func doesNotFlattenGlobalsOrIncludesInsideMatch() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let matched = directory.appendingPathComponent("matched.conf")
    try Data("Host leaked\n HostName leaked.example.com\n".utf8).write(to: matched)
    try Data("User global\nMatch all\n Include matched.conf\nHost independent\n HostName independent.example.com\n".utf8).write(to: root)

    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.accepted.isEmpty)
    #expect(preview.outcomes.rejected.count == 2)
    #expect(preview.outcomes.rejected.allSatisfy { $0.reasonCodes == [.unsupportedOption] })
  }

  @Test(arguments: ["User global", "ProxyCommand nc gateway 22"])
  func rejectsHostsDependentOnSupportedOrUnsupportedGlobalDirective(_ global: String) async throws {
    try await withFixture("\(global)\nHost first\n HostName first.example.com\nHost second\n HostName second.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.accepted.isEmpty)
      #expect(preview.outcomes.rejected.count == 2)
      #expect(preview.outcomes.rejected.allSatisfy { $0.reasonCodes == [.unsupportedOption] })
    }
  }

  @Test func rejectsHostDependentOnGlobalDirectiveFromInclude() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let globals = directory.appendingPathComponent("globals.conf")
    try Data("User inherited\n".utf8).write(to: globals)
    try Data("Include globals.conf\nHost dependent\n HostName dependent.example.com\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.unsupportedOption])
    #expect(preview.outcomes.accepted.isEmpty)
  }

  @Test func conditionalDirectiveDoesNotContaminateLaterIndependentHost() async throws {
    try await withFixture("Host before\n HostName before.example.com\nMatch all\n User conditional\nHost after\n HostName after.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["before", "after"])
    }
  }

  @Test func emptyHostSelectorUsesSpecificReason() async throws {
    try await withFixture("Host\n User deploy\nHost neighbor\n HostName neighbor.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.first?.reasonCodes == [.emptyHostSelector])
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test func parsesCaseInsensitiveKeywordEqualsForms() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let parts = directory.appendingPathComponent("parts")
    try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
    try Data("uSeR=deploy\nPoRt=2222\nSetEnv=FIRST=one SECOND=two\n".utf8).write(to: parts.appendingPathComponent("options.conf"))
    try Data("hOsT=prod # comment\nInClUdE=\"parts/*.conf\"\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    let profile = try #require(preview.outcomes.accepted.first)
    #expect(profile.displayName == "prod")
    #expect(profile.username == "deploy")
    #expect(profile.port == 2222)
    #expect(profile.supportedOptions.setEnv.map { "\($0.name)=\($0.value)" } == ["FIRST=one", "SECOND=two"])
  }

  @Test func parsesOptionalWhitespaceAroundDirectiveEqualsSeparator() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let parts = directory.appendingPathComponent("parts")
    try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
    try Data("User= deploy\nPort = 2200\nIdentityFile = key\nSetEnv = FIRST=one SECOND=two\nPermitLocalCommand = yes\nLocalCommand = echo \"literal\"\n".utf8).write(to: parts.appendingPathComponent("options.conf"))
    try Data("Host = prod\nInclude = \"parts/*.conf\"\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    let warned = try #require(preview.outcomes.warned.first)
    #expect(warned.profile.displayName == "prod")
    #expect(warned.profile.username == "deploy")
    #expect(warned.profile.port == 2200)
    #expect(warned.profile.identityFileReferences.map(\.path) == ["key"])
    #expect(warned.profile.supportedOptions.setEnv.map(\.name) == ["FIRST", "SECOND"])
    #expect(warned.profile.supportedOptions.localCommand == "echo \"literal\"")
  }

  @Test(arguments: ["Host =", "User =", "Port =", "Include ="])
  func rejectsEmptyOptionalEqualsValue(_ directive: String) async throws {
    let contents = directive.hasPrefix("Host")
      ? "\(directive)\n User deploy\nHost neighbor\n HostName neighbor.example.com\n"
      : "Host invalid\n \(directive)\nHost neighbor\n HostName neighbor.example.com\n"
    try await withFixture(contents) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let expected: SSHImportReasonCode = directive.hasPrefix("Host") ? .emptyHostSelector
        : directive.hasPrefix("User") ? .invalidUser
        : directive.hasPrefix("Port") ? .invalidPort : .includeUnavailable
      #expect(preview.outcomes.rejected.first?.reasonCodes == [expected])
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test func standaloneEqualsInsideSetEnvValuesIsNotDirectiveSeparator() async throws {
    try await withFixture("Host invalid\n SetEnv FOO = value\nHost neighbor\n SetEnv FOO=valid\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.first?.reasonCodes == [.invalidSetEnv])
      #expect(preview.outcomes.accepted.first?.supportedOptions.setEnv.map(\.value) == ["valid"])
    }
  }

  @Test(arguments: ["Host=", "User=", "Port=", "Include="])
  func rejectsEmptyKeywordEqualsValue(_ directive: String) async throws {
    let contents = directive.hasPrefix("Host")
      ? "\(directive)\n User deploy\nHost neighbor\n HostName neighbor.example.com\n"
      : "Host invalid\n \(directive)\nHost neighbor\n HostName neighbor.example.com\n"
    try await withFixture(contents) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      let expected: SSHImportReasonCode = directive.hasPrefix("Host") ? .emptyHostSelector
        : directive.hasPrefix("User") ? .invalidUser
        : directive.hasPrefix("Port") ? .invalidPort : .includeUnavailable
      #expect(preview.outcomes.rejected.first?.reasonCodes == [expected])
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test(arguments: ["Include missing.conf", "Include $HOME/config", "Include %d/config"])
  func reportsUnavailableTopLevelIncludeOccurrence(_ directive: String) async throws {
    try await withFixture("\(directive)\nHost independent\n HostName independent.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.first?.reasonCodes == [.includeUnavailable])
      #expect(preview.outcomes.rejected.first?.location.startLine == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["independent"])
    }
  }

  @Test func provenanceDeclarationCoversCompleteHostBlock() async throws {
    try await withFixture("Host first\n HostName first.example.com\n # comment\nHost second\n User deploy\nMatch all\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      let profiles = preview.outcomes.accepted
      #expect(profiles[0].sourceProvenance?.declaration.startLine == 1)
      #expect(profiles[0].sourceProvenance?.declaration.endLine == 3)
      #expect(profiles[1].sourceProvenance?.declaration.startLine == 4)
      #expect(profiles[1].sourceProvenance?.declaration.endLine == 5)
    }
  }

  @Test func danglingEscapeRejectsAffectedBlockOnly() async throws {
    try await withFixture("Host invalid\n User deploy\\\nHost neighbor\n HostName neighbor.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test(arguments: ["Host \"unterminated", "Host malformed\\"])
  func malformedHostDeclarationRejectsOnceAndPreservesValidAndWarnedNeighbors(
    _ malformedHost: String
  ) async throws {
    try await withFixture("""
      \(malformedHost)
        User ignored
      Host valid
        HostName valid.example.com
      Host warned
        PermitLocalCommand yes
        LocalCommand notify
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.rejected.first?.location.startLine == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["valid"])
      #expect(preview.outcomes.warned.map(\.profile.displayName) == ["warned"])
    }
  }

  @Test func localCommandExpansionDetectionRespectsEscapingAndSingleQuotes() async throws {
    try await withFixture("""
      Host escaped
        PermitLocalCommand yes
        LocalCommand echo \\$HOME \\%h
      Host single
        PermitLocalCommand yes
        LocalCommand echo '$HOME' '%h'
      Host double
        PermitLocalCommand yes
        LocalCommand echo "$HOME"
      Host raw
        PermitLocalCommand yes
        LocalCommand echo %h
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.warned.map(\.profile.supportedOptions.localCommand) == ["echo \\$HOME \\%h", "echo '$HOME' '%h'"])
      #expect(preview.outcomes.rejected.count == 2)
    }
  }

  @Test func boundsWildcardTraversalEvenWhenFewFilesMatch() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let branches = directory.appendingPathComponent("branches")
    for index in 0...SSHImportLimits.maxOccurrences {
      try FileManager.default.createDirectory(at: branches.appendingPathComponent(String(format: "%03d", index)), withIntermediateDirectories: true)
    }
    let root = directory.appendingPathComponent("config")
    try Data("Include branches/*/none/*.conf\nHost independent\n HostName independent.example.com\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.resourceLimitExceeded])
    #expect(preview.outcomes.accepted.map(\.displayName) == ["independent"])
  }

  @Test func resolvesTildeNestedAndExplicitExternalIncludes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let external = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: external) }
    let homeFixture = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ibudo-import-\(UUID().uuidString).conf")
    defer { try? FileManager.default.removeItem(at: homeFixture) }
    try Data("IdentityFile tilde\n".utf8).write(to: homeFixture)
    let nested = external.appendingPathComponent("nested.conf")
    try Data("SetEnv EXTERNAL=yes\n".utf8).write(to: nested)
    let bridge = directory.appendingPathComponent("bridge.conf")
    try Data("Include \(nested.path)\n".utf8).write(to: bridge)
    let root = directory.appendingPathComponent("config")
    try Data("Host paths\n Include ~/\(homeFixture.lastPathComponent)\n Include bridge.conf\n".utf8).write(to: root)

    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    let profile = try #require(preview.outcomes.accepted.first)
    #expect(profile.identityFileReferences.map(\.path) == ["tilde"])
    #expect(profile.supportedOptions.setEnv.map(\.name) == ["EXTERNAL"])
  }

  @Test func rootRemovedAfterSelectionButBeforeReadIsEmpty() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    try Data("Host removed\n".utf8).write(to: root)
    let importer = OpenSSHConfigImporter(beforeRootRead: { try? FileManager.default.removeItem(at: $0) })
    let preview = await importer.preview(rootURL: root)
    #expect(preview == (try SSHImportPreview()))
  }

  @Test func classifiesUnreadableRootAndUnreadableOrNonregularIncludes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let include = directory.appendingPathComponent("included.conf")
    try Data("Host dependent\n Include included.conf\nHost independent\n HostName independent.example.com\n".utf8).write(to: root)
    try Data("User hidden\n".utf8).write(to: include)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: include.path)
    let unreadableInclude = await OpenSSHConfigImporter().preview(rootURL: root)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: include.path)
    #expect(unreadableInclude.outcomes.rejected.count == 1)
    #expect(unreadableInclude.outcomes.accepted.map(\.displayName) == ["independent"])

    try FileManager.default.removeItem(at: include)
    try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
    let nonregularInclude = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(nonregularInclude.outcomes.rejected.count == 1)
    #expect(nonregularInclude.outcomes.accepted.map(\.displayName) == ["independent"])

    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
    let unreadableRoot = await OpenSSHConfigImporter().preview(rootURL: root)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.path)
    #expect(unreadableRoot.rootFailure == .unreadableRoot)
    #expect(unreadableRoot.outcomes.isEmpty)
  }

  @Test func detectsHardLinkCycleByPhysicalResourceIdentityBeforeSecondRead() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let alias = directory.appendingPathComponent("alias.conf")
    try Data("Host cycle\n Include alias.conf\n".utf8).write(to: root)
    try FileManager.default.linkItem(at: root, to: alias)
    let reads = ReadCounter()
    let importer = OpenSSHConfigImporter(onPhysicalRead: { _ in reads.increment() })

    let preview = await importer.preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.includeUnavailable])
    #expect(reads.value == 1)
  }

  @Test func detectsSymlinkCycleByPhysicalResourceIdentityBeforeSecondRead() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let alias = directory.appendingPathComponent("alias.conf")
    try Data("Host cycle\n Include alias.conf\n".utf8).write(to: root)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
    let reads = ReadCounter()
    let preview = await OpenSSHConfigImporter(onPhysicalRead: { _ in reads.increment() }).preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.includeUnavailable])
    #expect(reads.value == 1)
  }

  @Test func cachedAndUncachedReadsProduceEquivalentOrderedPreviews() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let shared = directory.appendingPathComponent("shared.conf")
    try Data("Host shared\n HostName shared.example.com\n".utf8).write(to: shared)
    try Data("Include shared.conf\nInclude shared.conf\n".utf8).write(to: root)
    let cachedReads = ReadCounter()
    let uncachedReads = ReadCounter()
    let cached = await OpenSSHConfigImporter(onPhysicalRead: { _ in cachedReads.increment() }).preview(rootURL: root)
    let uncached = await OpenSSHConfigImporter(usesByteCache: false, onPhysicalRead: { _ in uncachedReads.increment() }).preview(rootURL: root)
    #expect(cached == uncached)
    #expect(cachedReads.value == 2)
    #expect(uncachedReads.value == 3)
  }

  @Test func hardLinkAliasesSharePhysicalByteCacheButRetainOccurrenceProvenance() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let original = directory.appendingPathComponent("original.conf")
    let alias = directory.appendingPathComponent("alias.conf")
    try Data("IdentityFile shared\n".utf8).write(to: original)
    try FileManager.default.linkItem(at: original, to: alias)
    try Data("Host aliases\n Include alias.conf\n Include original.conf\n".utf8).write(to: root)
    let cachedReads = ReadCounter()
    let uncachedReads = ReadCounter()
    let cached = await OpenSSHConfigImporter(onPhysicalRead: { _ in cachedReads.increment() }).preview(rootURL: root)
    let uncached = await OpenSSHConfigImporter(usesByteCache: false, onPhysicalRead: { _ in uncachedReads.increment() }).preview(rootURL: root)
    #expect(cached == uncached)
    #expect(cachedReads.value == 2)
    #expect(uncachedReads.value == 3)
    let profile = try #require(cached.outcomes.accepted.first)
    #expect(profile.identityFileReferences.map(\.path) == ["shared", "shared"])
    #expect(profile.sourceProvenance?.contributingSpans.map(\.sourceID) == [alias.path, original.path])
  }

  @Test func nestedEmptyIncludeRejectsDependentHostAndPreservesIndependentOutcomes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let nested = directory.appendingPathComponent("nested.conf")
    try Data("Include =\n".utf8).write(to: nested)
    try Data("Host dependent\n Include nested.conf\nHost independent\n HostName independent.example.com\nHost warned\n PermitLocalCommand yes\n LocalCommand notify\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.includeUnavailable])
    #expect(preview.outcomes.accepted.map(\.displayName) == ["independent"])
    #expect(preview.outcomes.warned.map(\.profile.displayName) == ["warned"])
  }

  @Test func nestedGlobTraversalLimitDiscardsPartialMatchesAndRejectsDependentHost() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let groups = directory.appendingPathComponent("groups")
    let early = groups.appendingPathComponent("a")
    let overflow = groups.appendingPathComponent("z")
    try FileManager.default.createDirectory(at: early, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: overflow, withIntermediateDirectories: true)
    try Data("IdentityFile must-not-publish\n".utf8).write(to: early.appendingPathComponent("match.conf"))
    for index in 0...SSHImportLimits.maxOccurrences {
      try Data().write(to: overflow.appendingPathComponent(String(format: "%03d.txt", index)))
    }
    let nested = directory.appendingPathComponent("nested.conf")
    try Data("Include groups/*/*.conf\n".utf8).write(to: nested)
    let root = directory.appendingPathComponent("config")
    try Data("Host dependent\n Include nested.conf\nHost independent\n HostName independent.example.com\nHost warned\n PermitLocalCommand yes\n LocalCommand notify\n".utf8).write(to: root)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.rejected.first?.reasonCodes == [.resourceLimitExceeded])
    #expect(preview.outcomes.accepted.map(\.displayName) == ["independent"])
    #expect(preview.outcomes.warned.map(\.profile.displayName) == ["warned"])
  }

  @Test(arguments: ["*", "prod*", "!blocked other"])
  func unsupportedSelectorContextRejectsLaterLiteralCandidate(_ selector: String) async throws {
    try await withFixture("Host \(selector)\n User inherited\nHost prod\n HostName prod.example.com\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.accepted.isEmpty)
      #expect(preview.outcomes.rejected.count == 2)
      #expect(preview.outcomes.rejected.allSatisfy { $0.reasonCodes == [.unsupportedOption] })
    }
  }

  @Test func literalBeforeUnsupportedSelectorRemainsAccepted() async throws {
    try await withFixture("Host prior\n HostName prior.example.com\nHost *\n User inherited\n") { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["prior"])
      #expect(preview.outcomes.rejected.count == 1)
    }
  }

  @Test func unsupportedSelectorFromIncludeContaminatesLaterLiteralCandidate() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let included = directory.appendingPathComponent("patterns.conf")
    try Data("Host prod*\n User inherited\n".utf8).write(to: included)
    try Data("Include patterns.conf\nHost prod\n HostName prod.example.com\n".utf8).write(to: root)
    let before = try Data(contentsOf: root)
    let includedBefore = try Data(contentsOf: included)
    let preview = await OpenSSHConfigImporter().preview(rootURL: root)
    #expect(preview.outcomes.accepted.isEmpty)
    #expect(preview.outcomes.rejected.count == 2)
    #expect(try Data(contentsOf: root) == before)
    #expect(try Data(contentsOf: included) == includedBefore)
  }

  @Test func recoverableQuotingGrammarErrorRejectsOnlyAffectedBlock() async throws {
    try await withFixture("""
      Host invalid
        User "unterminated
      Host neighbor
        HostName neighbor.example.com
      """) { url in
      let preview = await OpenSSHConfigImporter().preview(rootURL: url)
      #expect(preview.rootFailure == nil)
      #expect(preview.outcomes.rejected.count == 1)
      #expect(preview.outcomes.accepted.map(\.displayName) == ["neighbor"])
    }
  }

  @Test func cancellationDuringOpenReadClosesHandleAndPublishesNothing() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("config")
    let original = Data((String(repeating: "# bytes\n", count: 100_000) + "Host late\n").utf8)
    try original.write(to: root)
    let opened = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let closes = ReadCounter()
    let importer = OpenSSHConfigImporter(
      onPhysicalRead: { _ in opened.signal(); release.wait() },
      onHandleClose: { _ in closes.increment() }
    )
    let task = Task { await importer.preview(rootURL: root) }
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        opened.wait()
        continuation.resume()
      }
    }
    task.cancel()
    release.signal()

    let preview = await task.value
    #expect(preview == (try SSHImportPreview()))
    #expect(closes.value == 1)
    #expect(try Data(contentsOf: root) == original)
  }

  private func withFixture(
    _ contents: String,
    operation: (URL) async throws -> Void
  ) async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("config")
    let original = Data(contents.utf8)
    try original.write(to: url)
    try await operation(url)
    #expect(try Data(contentsOf: url) == original)
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

private extension Array where Element == SSHImportOutcome {
  var accepted: [SSHProfile] {
    compactMap { if case .accepted(let candidate) = $0 { candidate.profile } else { nil } }
  }

  var warned: [SSHImportWarnedCandidate] {
    compactMap { if case .warned(let candidate) = $0 { candidate } else { nil } }
  }

  var rejected: [SSHImportRejection] {
    compactMap { if case .rejected(let rejection) = $0 { rejection } else { nil } }
  }
}

private final class ReadCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
