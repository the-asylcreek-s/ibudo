import Darwin
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitConflictResolutionServiceSwiftPMTests")
struct GitConflictResolutionServiceSwiftPMTests {
  @Test func stageAllRejectsUnresolvedAndMalformedConflictsThenStagesResolvedFiles() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let service = GitRepositoryMutationService(operationQueue: GitOperationQueue())
    for content in ["<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> topic\n", "<<<<<<< HEAD\nincomplete\n"] {
      try repo.write(content)
      do {
        _ = try await service.stageAll(repoRoot: repo.root.path, operationID: GitOperationID(UUID().uuidString))
        Issue.record("Stage All must refuse unresolved or malformed conflict markers")
      } catch {}
      #expect(!(try repo.git(["ls-files", "-u"])).isEmpty)
    }
    try repo.write("resolved\n")
    let completion = try await service.stageAll(repoRoot: repo.root.path, operationID: GitOperationID(UUID().uuidString))
    #expect(completion.commandStartedDisposition == .succeeded)
    #expect(try repo.git(["ls-files", "-u"]).isEmpty)
    #expect(try repo.git(["show", ":" + repo.path]) == "resolved\n")
  }

  @Test func stageAllRevalidatesConflictsAfterWaitingForMutationQueue() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try repo.write("resolved\n")
    let queue = GitOperationQueue(beforeStartGateOpen: {
      try? repo.write("<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> topic\n")
    })
    let service = GitRepositoryMutationService(operationQueue: queue)
    do {
      _ = try await service.stageAll(repoRoot: repo.root.path, operationID: GitOperationID(UUID().uuidString))
      Issue.record("Stage All must validate the bytes at execution, not acceptance")
    } catch let error as GitContractError {
      #expect(error.message == "Resolve every conflict marker before staging all files.")
    }
    #expect(!(try repo.git(["ls-files", "-u"])).isEmpty)
  }

  @Test func replacementPreservesSourceMetadataAndAllowsSystemGeneratedAccessControl() {
    let source = ["com.apple.provenance": Data([1]), "user.review": Data([2])]
    var replacement = source
    replacement["com.apple.macl"] = Data([3])
    #expect(GitConflictLocalFile.preservesAttributes(source, in: replacement))
    #expect(GitConflictLocalFile.preservesAttributes(replacement, in: replacement))
    var changed = replacement
    changed["com.apple.provenance"] = Data([4])
    #expect(!GitConflictLocalFile.preservesAttributes(source, in: changed))
    changed = replacement
    changed["user.review"] = nil
    #expect(!GitConflictLocalFile.preservesAttributes(source, in: changed))
    changed = replacement
    changed["user.unexpected"] = Data([5])
    #expect(!GitConflictLocalFile.preservesAttributes(source, in: changed))
    changed = replacement
    changed["com.apple.macl"] = Data([6])
    #expect(!GitConflictLocalFile.preservesAttributes(replacement, in: changed))
  }

  @Test func acceptBothUndoAndStagePreserveBytesAndMode() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let bytes = "before\r\n<<<<<<< HEAD\r\nours\r\n||||||| base\r\nbase\r\n=======\r\ntheirs\r\n>>>>>>> topic\r\nafter"
    try repo.write(bytes)
    #expect(chmod(repo.file.path, 0o755) == 0)
    let initial = try await repo.service.load(path: repo.path)
    let resolved = try await repo.service.accept(initial, regionID: initial.document.regions[0].id,
      action: .both, contextMatches: { true })
    #expect(resolved.document.data == Data("before\r\nours\r\ntheirs\r\nafter".utf8))
    #expect(resolved.document.regions.isEmpty)
    #expect(try repo.git(["ls-files", "-u"]).contains(" 2\t"))
    #expect(try FileManager.default.attributesOfItem(atPath: repo.file.path)[.posixPermissions] as? Int == 0o755)
    let recovery = try FileManager.default.contentsOfDirectory(at: repo.root.appendingPathComponent(".git/ibudo-conflict-recovery"), includingPropertiesForKeys: nil).first { $0.pathExtension != "path" }
    #expect(try Data(contentsOf: #require(recovery)) == initial.document.data)
    let undone = try await repo.service.restore(expectedSnapshot: resolved, data: initial.document.data, contextMatches: { true })
    #expect(undone.document.data == initial.document.data)
    #expect(undone.document.regions.count == 1)
    let final = try await repo.service.accept(undone, regionID: undone.document.regions[0].id,
      action: .incoming, contextMatches: { true })
    try await repo.service.stage(final, contextMatches: { true })
    #expect(try repo.git(["ls-files", "-u"]).isEmpty)
    #expect(try repo.git(["show", ":" + repo.path]) == "before\r\ntheirs\r\nafter")
  }

  @Test func rebaseCurrentIsNewBaseAndIncomingIsReplayedCommit() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try repo.git(["merge", "--abort"])
    try repo.git(["checkout", "topic"])
    _ = try repo.git(["rebase", "main"], allowedFailure: true)
    let snapshot = try await repo.service.load(path: repo.path)
    let region = try #require(snapshot.document.regions.first)
    #expect(snapshot.currentLabel == "HEAD")
    #expect(snapshot.incomingLabel.contains("incoming fixture"))
    #expect(snapshot.document.data.subdata(in: region.currentRange) == Data("ours\n".utf8))
    #expect(snapshot.document.data.subdata(in: region.incomingRange) == Data("theirs\n".utf8))
    let resolved = try await repo.service.accept(snapshot, regionID: region.id, action: .both, contextMatches: { true })
    #expect(resolved.document.data == Data("ours\ntheirs\n".utf8))
    #expect(try !repo.git(["ls-files", "-u"]).isEmpty)
    try await repo.service.stage(resolved, contextMatches: { true })
    #expect(try repo.git(["ls-files", "-u"]).isEmpty)
    #expect(FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(".git/rebase-merge").path))
  }

  @Test func staleBytesAndIdentityRefuseReplacement() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let initial = try await repo.service.load(path: repo.path)
    try repo.write("external edit\n")
    await #expect(throws: GitConflictServiceError.staleSnapshot) {
      try await repo.service.accept(initial, regionID: initial.document.regions[0].id, action: .current, contextMatches: { true })
    }
    #expect(try Data(contentsOf: repo.file) == Data("external edit\n".utf8))
    try initial.document.data.write(to: repo.file, options: .atomic)
    await #expect(throws: GitConflictServiceError.staleSnapshot) {
      try await repo.service.accept(initial, regionID: initial.document.regions[0].id, action: .incoming, contextMatches: { true })
    }
  }

  @Test func staleIndexAndOperationRefuseReplacement() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let initial = try await repo.service.load(path: repo.path)
    try repo.git(["update-index", "--cacheinfo", "100644", try repo.git(["rev-parse", "HEAD:" + repo.path]).trimmingCharacters(in: .newlines), repo.path])
    await #expect(throws: GitConflictServiceError.self) {
      try await repo.service.accept(initial, regionID: initial.document.regions[0].id, action: .current, contextMatches: { true })
    }
    #expect(try Data(contentsOf: repo.file) == initial.document.data)
  }

  @Test func contextChangeAndUnresolvedStageDoNotMutate() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let initial = try await repo.service.load(path: repo.path)
    await #expect(throws: GitConflictServiceError.contextChanged) {
      try await repo.service.accept(initial, regionID: initial.document.regions[0].id, action: .current, contextMatches: { false })
    }
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.stage(initial, contextMatches: { true }) }
    #expect(try Data(contentsOf: repo.file) == initial.document.data)
  }

  @Test func customMarkerWidthAndMalformedMarkers() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try Data("*.txt conflict-marker-size=10\n".utf8).write(to: repo.root.appendingPathComponent(".gitattributes"))
    try repo.write("<<<<<<<<<< HEAD\none\n==========\ntwo\n>>>>>>>>>> topic\n")
    let snapshot = try await repo.service.load(path: repo.path)
    #expect(snapshot.markerWidth == 10)
    #expect(snapshot.document.regions.count == 1)
    try repo.write("<<<<<<<<<< HEAD\none\n==========\ntwo\n")
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.load(path: repo.path) }
  }

  @Test func rejectsBinarySymlinkAndHardlink() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try Data([0, 1, 2]).write(to: repo.file)
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.load(path: repo.path) }
    try repo.write("text\n")
    try FileManager.default.linkItem(at: repo.file, to: repo.root.appendingPathComponent("linked"))
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.load(path: repo.path) }
    try FileManager.default.removeItem(at: repo.file)
    try FileManager.default.createSymbolicLink(at: repo.file, withDestinationURL: repo.root.appendingPathComponent("linked"))
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.load(path: repo.path) }
  }

  @Test func bothAddedAndOperationMetadataChange() async throws {
    let repo = try ConflictRepository(bothAdded: true)
    defer { repo.remove() }
    let snapshot = try await repo.service.load(path: repo.path)
    #expect(snapshot.document.regions.count == 1)
    try Data("changed operation\n".utf8).write(to: repo.root.appendingPathComponent(".git/MERGE_HEAD"))
    await #expect(throws: GitConflictServiceError.staleSnapshot) {
      try await repo.service.accept(snapshot, regionID: snapshot.document.regions[0].id,
        action: .current, contextMatches: { true })
    }
    #expect(try Data(contentsOf: repo.file) == snapshot.document.data)
  }

  @Test func editorSaveAfterPublicationCannotCreateUndoAuthority() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let snapshot = try await repo.service.load(path: repo.path)
    let desired = Data("ours\n".utf8)
    for sameBytes in [false, true] {
      let current = try await repo.service.load(path: repo.path)
      let access = GitLocalConflictFileAccess(runner: GitProcessCommandRunner(), afterPublication: {
        try (sameBytes ? desired : Data("editor save\n".utf8)).write(to: repo.file, options: .atomic)
      })
      await #expect(throws: GitConflictServiceError.outcomeUncertain) {
        try await access.replace(repositoryID: snapshot.repositoryID, path: repo.path,
          expected: current.capture, data: desired)
      }
      #expect(try Data(contentsOf: repo.file) == (sameBytes ? desired : Data("editor save\n".utf8)))
    }
  }

  @Test func contextRetargetDuringPreflightRefusesPublication() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let snapshot = try await repo.service.load(path: repo.path)
    let gate = ConflictContextGate()
    await #expect(throws: GitConflictServiceError.contextChanged) {
      try await repo.service.accept(snapshot, regionID: snapshot.document.regions[0].id,
        action: .current, contextMatches: { await gate.matches() })
    }
    #expect(try Data(contentsOf: repo.file) == snapshot.document.data)
  }

  @Test func replacedGitDirectoryRefusesMutation() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let snapshot = try await repo.service.load(path: repo.path)
    let git = repo.root.appendingPathComponent(".git")
    let saved = repo.root.appendingPathComponent(".git-saved")
    try FileManager.default.moveItem(at: git, to: saved)
    try FileManager.default.copyItem(at: saved, to: git)
    await #expect(throws: GitConflictServiceError.staleSnapshot) {
      try await repo.service.accept(snapshot, regionID: snapshot.document.regions[0].id,
        action: .current, contextMatches: { true })
    }
    #expect(try Data(contentsOf: repo.file) == snapshot.document.data)
  }

  @Test func modeChangeAndOversizedLineCountAreRefused() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let snapshot = try await repo.service.load(path: repo.path)
    #expect(chmod(repo.file.path, 0o755) == 0)
    await #expect(throws: GitConflictServiceError.staleSnapshot) {
      try await repo.service.accept(snapshot, regionID: snapshot.document.regions[0].id,
        action: .current, contextMatches: { true })
    }
    try repo.write(String(repeating: "line\n", count: 20_001))
    await #expect(throws: GitConflictServiceError.self) { try await repo.service.load(path: repo.path) }
  }

  @Test func acceptedCurrentRemainsVisibleWhenDiffIsEmpty() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let initial = try await repo.service.load(path: repo.path)
    let result = try await repo.service.accept(initial, regionID: initial.document.regions[0].id,
      action: .current, contextMatches: { true })
    #expect(result.document.regions.isEmpty)
    #expect(result.diff.hunks?.flatMap(\.lines).contains { $0.content == "ours" } == true)
  }

  @Test func stageAllReadsRepositoryWideStateOncePerPass() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try repo.addSecondConflict()
    try repo.write("resolved\n")
    try Data("resolved\n".utf8).write(to: repo.root.appendingPathComponent(ConflictRepository.secondPath))
    let runner = CountingGitRunner()
    let service = GitConflictResolutionService(repositoryID: GitRepositoryID(root: repo.root.path),
      commandRunner: runner, files: GitLocalRepositoryFiles(), operationQueue: GitOperationQueue())

    try await service.validateStageAll()

    let commands = runner.commands
    let conflicts = 2
    let repositoryWide = commands.filter { $0.first == "rev-parse" }.count
    let perFile = commands.filter { ["status", "ls-files", "check-attr"].contains($0.first) && $0.contains("--") }.count
    #expect(repositoryWide == 3 * 3, "three repo-wide reads per pass, two passes, and once more after the second")
    #expect(perFile == 2 * 3 * conflicts, "status, ls-files and check-attr per file, per pass")
  }

  @Test func stageAllRefusesWhenHeadMovesDuringTheSecondPass() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    try repo.addSecondConflict()
    try repo.write("resolved\n")
    try Data("resolved\n".utf8).write(to: repo.root.appendingPathComponent(ConflictRepository.secondPath))
    let mover = HeadMover(repo: repo)
    let service = GitConflictResolutionService(repositoryID: GitRepositoryID(root: repo.root.path),
      commandRunner: CountingGitRunner(beforeRun: mover.observe), files: GitLocalRepositoryFiles(),
      operationQueue: GitOperationQueue())

    await #expect(throws: GitConflictServiceError.staleSnapshot) { try await service.validateStageAll() }
    #expect(mover.moved)
  }

  @Test func singleFileLoadKeepsItsRepositoryWideReads() async throws {
    let repo = try ConflictRepository()
    defer { repo.remove() }
    let runner = CountingGitRunner()
    let service = GitConflictResolutionService(repositoryID: GitRepositoryID(root: repo.root.path),
      commandRunner: runner, files: GitLocalRepositoryFiles(), operationQueue: GitOperationQueue())

    _ = try await service.load(path: repo.path)

    // load captures twice (before and after the diff read), three repo-wide reads each.
    #expect(runner.commands.filter { $0.first == "rev-parse" }.count == 2 * 3)
  }
}

private final class CountingGitRunner: GitCommandRunning, @unchecked Sendable {
  private let inner = GitProcessCommandRunner()
  private let beforeRun: @Sendable ([String]) -> Void
  private let lock = NSLock()
  private var recorded: [[String]] = []
  init(beforeRun: @escaping @Sendable ([String]) -> Void = { _ in }) { self.beforeRun = beforeRun }
  var commands: [[String]] { lock.withLock { recorded } }
  var boundRepositoryID: GitRepositoryID? { inner.boundRepositoryID }
  var usesServerRepositoryPaths: Bool { inner.usesServerRepositoryPaths }
  func repositoryID(forRoot root: String) -> GitRepositoryID { inner.repositoryID(forRoot: root) }
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    lock.withLock { recorded.append(request.arguments) }
    beforeRun(request.arguments)
    return await inner.run(request)
  }
  func run(_ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void) async -> GitCommandResult {
    lock.withLock { recorded.append(request.arguments) }
    beforeRun(request.arguments)
    return await inner.run(request, onStart: onStart)
  }
}

/// Moves HEAD to a new commit when Stage All's second pass starts capturing files, which only the
/// repository-wide reads can notice: the unmerged files' status and index entries stay the same.
private final class HeadMover: @unchecked Sendable {
  private let repo: ConflictRepository
  private let lock = NSLock()
  private var unmergedListings = 0
  private var didMove = false
  init(repo: ConflictRepository) { self.repo = repo }
  var moved: Bool { lock.withLock { didMove } }

  func observe(_ arguments: [String]) {
    let move = lock.withLock {
      if arguments.first == "diff" { unmergedListings += 1 }
      guard arguments.first == "status", unmergedListings == 2, !didMove else { return false }
      didMove = true
      return true
    }
    guard move else { return }
    let tree = (try? repo.git(["rev-parse", "HEAD^{tree}"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let commit = (try? repo.git(["commit-tree", tree, "-p", "HEAD", "-m", "moved"]))?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    _ = try? repo.git(["update-ref", "HEAD", commit])
  }
}

private final class ConflictRepositoryTemplates: @unchecked Sendable {
  static let shared = ConflictRepositoryTemplates()
  private let lock = NSLock()
  private var templates: [Bool: URL] = [:]

  func template(bothAdded: Bool) throws -> URL {
    lock.lock()
    defer { lock.unlock() }
    if let existing = templates[bothAdded], FileManager.default.fileExists(atPath: existing.path) {
      return existing
    }
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("ibudo-conflict-template-\(bothAdded ? "both" : "modify")-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try ConflictRepository.populate(at: root, bothAdded: bothAdded)
    templates[bothAdded] = root
    return root
  }
}

private struct ConflictRepository: Sendable {
  let root: URL
  let path = "sample.txt"
  var file: URL { root.appendingPathComponent(path) }
  var service: GitConflictResolutionService {
    GitConflictResolutionService(repositoryID: GitRepositoryID(root: root.path),
      commandRunner: GitProcessCommandRunner(), files: GitLocalRepositoryFiles(), operationQueue: GitOperationQueue())
  }

  init(bothAdded: Bool = false) throws {
    let template = try ConflictRepositoryTemplates.shared.template(bothAdded: bothAdded)
    root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("ibudo-conflict-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: template, to: root)
  }

  static func populate(at root: URL, bothAdded: Bool) throws {
    try git(at: root, ["init", "-b", "main"])
    try git(at: root, ["config", "user.name", "Ibudo Test"])
    try git(at: root, ["config", "user.email", "test@example.invalid"])
    try git(at: root, ["config", "commit.gpgsign", "false"])
    if bothAdded { try Data("fixture".utf8).write(to: root.appendingPathComponent("seed")) }
    else { try Data("base\n".utf8).write(to: root.appendingPathComponent("sample.txt")) }
    try git(at: root, ["add", "."])
    try git(at: root, ["commit", "-m", "base fixture"])
    try git(at: root, ["checkout", "-b", "topic"])
    try Data("theirs\n".utf8).write(to: root.appendingPathComponent("sample.txt"))
    try git(at: root, ["add", "."])
    try git(at: root, ["commit", "-am", "incoming fixture"])
    try git(at: root, ["checkout", "main"])
    try Data("ours\n".utf8).write(to: root.appendingPathComponent("sample.txt"))
    try git(at: root, ["add", "."])
    try git(at: root, ["commit", "-am", "current fixture"])
    _ = try git(at: root, ["merge", "topic"], allowedFailure: true)
  }

  static let secondPath = "second.txt"

  /// Merges `topic` again over a second file so two paths are unmerged.
  func addSecondConflict() throws {
    try git(["merge", "--abort"])
    let second = root.appendingPathComponent(Self.secondPath)
    try git(["checkout", "-q", "main"])
    try Data("base\n".utf8).write(to: second)
    try git(["add", "."]); try git(["commit", "-qm", "second base"])
    try git(["checkout", "-q", "topic"])
    try Data("theirs\n".utf8).write(to: second)
    try git(["add", "."]); try git(["commit", "-qm", "second theirs"])
    try git(["checkout", "-q", "main"])
    try Data("ours\n".utf8).write(to: second)
    try git(["add", "."]); try git(["commit", "-qm", "second ours"])
    try git(["merge", "topic"], allowedFailure: true)
  }

  func remove() { try? FileManager.default.removeItem(at: root) }
  func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
  @discardableResult func git(_ arguments: [String], allowedFailure: Bool = false) throws -> String {
    try Self.git(at: root, arguments, allowedFailure: allowedFailure)
  }

  @discardableResult static func git(
    at root: URL, _ arguments: [String], allowedFailure: Bool = false
  ) throws -> String {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    let error = Pipe()
    process.standardError = error
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 || allowedFailure else { throw CocoaError(.fileReadUnknown) }
    return String(decoding: data, as: UTF8.self)
  }
}

private actor ConflictContextGate {
  var checks = 0
  func matches() -> Bool { checks += 1; return checks < 3 }
}
