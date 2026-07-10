import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("LocalFileSearchIndexServiceSwiftPMTests")
struct LocalFileSearchIndexServiceSwiftPMTests {
  @Test
  func rebuildWorkRunsOffMainThreadWhenCalledFromMainActor() async throws {
    let directory = try FileSearchTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.write("README.md", contents: "readme")
    let service = LocalFileSearchIndexService()

    let result = try await MainActor.run {
      Task {
        await service.rebuild(try Self.request(root: directory.url))
      }
    }.value

    #expect(result.records.map(\.basename) == ["README.md"])
    #expect(result.diagnostics.executedOnMainThread == false)
  }

  @Test
  func recordCountBudgetReturnsPartialLimitedResult() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    for index in 0..<5 {
      fileSystem.addFile("/tmp/project/file-\(index).txt")
    }
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(
      try Self.request(
        rootPath: "/tmp/project",
        budget: FileSearchScannerBudget(maxRecordCount: 3)
      )
    )

    #expect(result.records.count == 3)
    #expect(result.summary.indexedCount == 3)
    #expect(result.summary.limitedCount == 1)
    #expect(result.summary.limitReasons == [.recordCount])
    #expect(result.status == .limited(result.summary))
  }

  @Test
  func recordCountBudgetStopsStreamingBeforeAllChildNamesAreYielded() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    for index in 0..<100 {
      fileSystem.addFile("/tmp/project/file-\(String(format: "%03d", index)).txt")
    }
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(
      try Self.request(
        rootPath: "/tmp/project",
        budget: FileSearchScannerBudget(maxRecordCount: 3)
      )
    )

    #expect(result.records.count == 3)
    #expect(result.status == .limited(result.summary))
    #expect(fileSystem.yieldedChildNameCount(for: "/tmp/project") == 4)
  }

  @Test
  func depthBudgetStopsBeforeVisitingDescendantsBeyondDepthLimit() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    var current = "/tmp/project"
    for index in 1...35 {
      current += "/level-\(index)"
      fileSystem.addDirectory(current)
    }
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.count == 32)
    #expect(result.records.contains { $0.relativePath == "level-1/level-2/level-3/level-4/level-5/level-6/level-7/level-8/level-9/level-10/level-11/level-12/level-13/level-14/level-15/level-16/level-17/level-18/level-19/level-20/level-21/level-22/level-23/level-24/level-25/level-26/level-27/level-28/level-29/level-30/level-31/level-32" })
    #expect(result.records.contains { $0.relativePath.contains("level-33") } == false)
    #expect(fileSystem.visitedDirectories.contains { $0.contains("level-33") } == false)
    #expect(result.summary.limitReasons.contains(.depth))
    #expect(result.summary.maxDepthVisited == 32)
    #expect(result.diagnostics.maxDepthVisited == 32)
    #expect(result.status == .limited(result.summary))
  }

  @Test
  func depthBudgetStopsStreamingBeyondLimitAfterFirstChildName() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    let maxDepthDirectory = "/tmp/project/" + (1...32).map { "level-\($0)" }.joined(separator: "/")
    var current = "/tmp/project"
    for index in 1...32 {
      current += "/level-\(index)"
      fileSystem.addDirectory(current)
    }
    for index in 0..<100 {
      fileSystem.addFile("\(maxDepthDirectory)/too-deep-\(String(format: "%03d", index)).txt")
    }
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.count == 32)
    #expect(result.records.contains { $0.relativePath.contains("too-deep") } == false)
    #expect(result.summary.limitReasons.contains(.depth))
    #expect(fileSystem.yieldedChildNameCount(for: maxDepthDirectory) == 1)
  }

  @Test
  func elapsedBudgetRetainsAcceptedRecordsAndStopsLaterTraversal() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    fileSystem.addFile("/tmp/project/accepted.txt")
    fileSystem.addFile("/tmp/project/late.txt")
    let clock = AdvancingFileSearchClock(milliseconds: [0, 1_000, 1_000, 6_000])
    let service = LocalFileSearchIndexService(fileSystem: fileSystem, clock: clock)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.map(\.basename) == ["accepted.txt"])
    #expect(result.summary.limitReasons == [.elapsedTime])
    #expect(result.summary.elapsedMilliseconds == 6_000)
    #expect(result.diagnostics.elapsedMilliseconds == 6_000)
    #expect(result.status == .limited(result.summary))
  }

  @Test
  func elapsedBudgetStopsBeforeRootChildListingWhenAlreadyExpired() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    fileSystem.addFile("/tmp/project/expensive.txt")
    let clock = AdvancingFileSearchClock(milliseconds: [0, 6_000])
    let service = LocalFileSearchIndexService(fileSystem: fileSystem, clock: clock)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.isEmpty)
    #expect(fileSystem.visitedDirectories.isEmpty)
    #expect(result.summary.limitReasons == [.elapsedTime])
    #expect(result.status == .limited(result.summary))
  }

  @Test
  func rootChildListingFailureFailsRootWithoutRecords() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project", childReadError: CocoaError(.fileReadNoPermission))
    fileSystem.addFile("/tmp/project/README.md")
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.isEmpty)
    #expect(result.status == .failed(.unreadable, nil))
  }

  @Test
  func cancellationCancelsDetachedScanAndReturnsStaleFailure() async throws {
    let fileSystem = BlockingFileSearchFileSystem(rootPath: "/tmp/project")
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)
    let task = Task {
      await service.rebuild(try Self.request(rootPath: "/tmp/project"))
    }
    await fileSystem.waitUntilRootListingStarted()

    task.cancel()
    await fileSystem.releaseRootListing()
    let result = try await task.value

    #expect(fileSystem.wasRootListingCancelled)
    #expect(result.records.isEmpty)
    #expect(result.status == .failed(.staleResult, nil))
  }

  @Test
  func symlinkPointingOutsideRootDoesNotAddRecord() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    fileSystem.addSymlink("/tmp/project/outside-link", resolvedPath: "/tmp/outside/secret.txt")
    fileSystem.addFile("/tmp/project/inside.txt")
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.map(\.basename) == ["inside.txt"])
    #expect(result.summary.skippedCount == 1)
  }

  @Test
  func hiddenAndStaticNoiseSubtreesAreExcludedFromScannerOutput() async throws {
    let directory = try FileSearchTemporaryDirectory()
    defer { try? directory.remove() }
    for noiseName in [".git", "node_modules", "vendor", "dist", "build", "target", ".next", ".svelte-kit", ".cache", ".build", ".swiftpm", ".DS_Store"] {
      try directory.mkdir(noiseName)
      try directory.write("\(noiseName)/ignored.txt", contents: "ignored")
    }
    try directory.write(".env", contents: "secret")
    try directory.write(".config/settings.json", contents: "{}")
    try directory.write("README.md", contents: "readme")
    let service = LocalFileSearchIndexService()

    let result = await service.rebuild(try Self.request(root: directory.url))

    #expect(result.records.map(\.relativePath) == ["README.md"])
    #expect(result.records.contains { $0.relativePath.contains("ignored.txt") } == false)
    #expect(result.summary.skippedCount == 14)
    #expect(result.summary.limitReasons.isEmpty)
    #expect(result.status == .ready(result.summary))
  }

  @Test
  func hiddenDirectoryIsPrunedBeforeMaterializingItsChildren() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    fileSystem.addDirectory("/tmp/project/.config")
    fileSystem.addFile("/tmp/project/.config/settings.json")
    fileSystem.addFile("/tmp/project/README.md")
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(result.records.map(\.relativePath) == ["README.md"])
    #expect(fileSystem.fileInfoRequests == ["/tmp/project", "/tmp/project/README.md"])
    #expect(fileSystem.visitedDirectories == ["/tmp/project"])
    #expect(result.summary.skippedCount == 1)
  }

  @Test
  func unreadableChildDirectoryIsSkippedWithoutFailingRoot() async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addDirectory("/tmp/project")
    fileSystem.addDirectory("/tmp/project/private", childReadError: CocoaError(.fileReadNoPermission))
    fileSystem.addFile("/tmp/project/README.md")
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(try Self.request(rootPath: "/tmp/project"))

    #expect(Set(result.records.map(\.basename)) == ["private", "README.md"])
    #expect(result.status == .ready(result.summary))
    #expect(result.summary.skippedCount == 1)
  }

  @Test(arguments: [
    ("ssh://example.com/project", FileSearchIndexStatus.unavailable(.remoteUnavailable)),
    ("/tmp/missing", FileSearchIndexStatus.unavailable(.missing)),
    ("/tmp/file.txt", FileSearchIndexStatus.failed(.notDirectory, nil)),
    ("/tmp/unreadable", FileSearchIndexStatus.failed(.unreadable, nil)),
  ])
  func invalidOrUnavailableRootsReturnExplicitStatus(
    rootPath: String,
    expectedStatus: FileSearchIndexStatus
  ) async throws {
    let fileSystem = FakeFileSearchFileSystem(rootPath: "/tmp/project")
    fileSystem.addFile("/tmp/file.txt")
    fileSystem.addDirectory("/tmp/unreadable", isReadable: false)
    let service = LocalFileSearchIndexService(fileSystem: fileSystem)

    let result = await service.rebuild(Self.rawRequest(rootPath: rootPath))

    #expect(result.records.isEmpty)
    #expect(result.status == expectedStatus)
  }

  private static func request(
    root url: URL,
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) throws -> LocalFileSearchIndexRequest {
    try request(rootPath: url.path, budget: budget)
  }

  private static func request(
    rootPath: String,
    budget: FileSearchScannerBudget = FileSearchScannerBudget()
  ) throws -> LocalFileSearchIndexRequest {
    LocalFileSearchIndexRequest(
      rootIdentity: try rootIdentity(rootPath: rootPath),
      budget: budget
    )
  }

  private static func rawRequest(rootPath: String) -> LocalFileSearchIndexRequest {
    LocalFileSearchIndexRequest(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      rootPath: rootPath,
      sourcePaneContentID: "pane"
    )
  }

  private static func rootIdentity(rootPath: String) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      rootPath: rootPath,
      sourcePaneContentID: "pane"
    )
  }
}

private final class FakeFileSearchFileSystem: LocalFileSearchFileSystem, @unchecked Sendable {
  private let rootPath: String
  private var nodes: [String: LocalFileSearchFileInfo] = [:]
  private var children: [String: [String]] = [:]
  private var resolvedPaths: [String: String] = [:]
  private var childReadErrors: [String: Error] = [:]
  private var yieldedChildNameCounts: [String: Int] = [:]
  private(set) var visitedDirectories: [String] = []
  private(set) var fileInfoRequests: [String] = []

  init(rootPath: String) {
    self.rootPath = rootPath
  }

  func addDirectory(_ path: String, isReadable: Bool = true, childReadError: Error? = nil) {
    nodes[path] = LocalFileSearchFileInfo(
      path: path,
      kind: .directory,
      byteSize: nil,
      modificationDate: nil,
      isReadable: isReadable
    )
    addChildPath(path)
    if let childReadError {
      childReadErrors[path] = childReadError
    }
  }

  func addFile(_ path: String) {
    nodes[path] = LocalFileSearchFileInfo(
      path: path,
      kind: .file,
      byteSize: 1,
      modificationDate: nil,
      isReadable: true
    )
    addChildPath(path)
  }

  func addSymlink(_ path: String, resolvedPath: String) {
    nodes[path] = LocalFileSearchFileInfo(
      path: path,
      kind: .symlink,
      byteSize: nil,
      modificationDate: nil,
      isReadable: true
    )
    resolvedPaths[path] = resolvedPath
    addChildPath(path)
  }

  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo? {
    fileInfoRequests.append(path)
    return nodes[path]
  }

  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws {
    visitedDirectories.append(directoryPath)
    if let error = childReadErrors[directoryPath] {
      throw error
    }
    for childName in children[directoryPath, default: []] {
      yieldedChildNameCounts[directoryPath, default: 0] += 1
      guard try visitor(childName) else {
        return
      }
    }
  }

  func resolvedPath(for path: String) -> String {
    resolvedPaths[path] ?? path
  }

  func yieldedChildNameCount(for directoryPath: String) -> Int {
    yieldedChildNameCounts[directoryPath, default: 0]
  }

  private func addChildPath(_ path: String) {
    guard path != rootPath else {
      children[path, default: []] = children[path, default: []]
      return
    }
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    children[parent, default: []].append(URL(fileURLWithPath: path).lastPathComponent)
    children[parent, default: []].sort()
  }
}

private final class BlockingFileSearchFileSystem: LocalFileSearchFileSystem, @unchecked Sendable {
  private let rootPath: String
  private let rootListingStarted = DispatchSemaphore(value: 0)
  private let releaseRootListingSemaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var rootListingCancelled = false

  init(rootPath: String) {
    self.rootPath = rootPath
  }

  var wasRootListingCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return rootListingCancelled
  }

  func waitUntilRootListingStarted() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        self.rootListingStarted.wait()
        continuation.resume()
      }
    }
  }

  func releaseRootListing() async {
    releaseRootListingSemaphore.signal()
  }

  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo? {
    guard path == rootPath else {
      return nil
    }
    return LocalFileSearchFileInfo(path: path, kind: .directory, isReadable: true)
  }

  func visitChildNames(
    at directoryPath: String,
    _ visitor: (_ childName: String) throws -> Bool
  ) throws {
    rootListingStarted.signal()
    releaseRootListingSemaphore.wait()
    if Task.isCancelled {
      lock.lock()
      rootListingCancelled = true
      lock.unlock()
    }
    _ = try visitor("late.txt")
  }

  func resolvedPath(for path: String) -> String {
    path
  }
}

private final class AdvancingFileSearchClock: LocalFileSearchClock, @unchecked Sendable {
  private var milliseconds: [Int]

  init(milliseconds: [Int]) {
    self.milliseconds = milliseconds
  }

  func nowMilliseconds() -> Int {
    if milliseconds.isEmpty {
      return 7_000
    }
    return milliseconds.removeFirst()
  }
}

private struct FileSearchTemporaryDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-file-search-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func mkdir(_ relativePath: String) throws {
    try FileManager.default.createDirectory(
      at: url.appendingPathComponent(relativePath, isDirectory: true),
      withIntermediateDirectories: true
    )
  }

  @discardableResult
  func write(_ relativePath: String, contents: String) throws -> URL {
    let fileURL = url.appendingPathComponent(relativePath, isDirectory: false)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: fileURL)
    return fileURL
  }

  func remove() throws {
    try FileManager.default.removeItem(at: url)
  }
}
