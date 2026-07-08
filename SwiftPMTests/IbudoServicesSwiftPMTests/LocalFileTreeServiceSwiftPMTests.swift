import Darwin
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("LocalFileTreeServiceSwiftPMTests")
struct LocalFileTreeServiceSwiftPMTests {
  @Test
  func listsClassifiedEntries() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.mkdir("Sources")
    try directory.write("README.md", contents: "readme")
    try directory.mkdir("Ibudo.app")
    try directory.symlink("README-link.md", destination: "README.md")
    try directory.fifo("events.pipe")
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url))

    let listing = try loadedListing(result.state)
    #expect(listing.entries.associateByName()["Sources"]?.kind == .directory)
    #expect(listing.entries.associateByName()["README.md"]?.kind == .file)
    #expect(listing.entries.associateByName()["README-link.md"]?.kind == .symlink)
    #expect(listing.entries.associateByName()["Ibudo.app"]?.kind == .package)
    #expect(listing.entries.associateByName()["events.pipe"]?.kind == .unknown)
  }

  @Test
  func appliesDefaultFiltersAndCanShowHiddenNoise() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.write(".env", contents: "secret")
    try directory.mkdir("node_modules")
    try directory.write("Package.swift", contents: "// swift")
    let service = LocalFileTreeService()

    let hiddenResult = await service.list(try Self.request(root: directory.url))
    let visibleResult = await service.list(
      try Self.request(
        root: directory.url,
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true)
      )
    )

    #expect(try loadedListing(hiddenResult.state).entries.map(\.name) == ["Package.swift"])
    #expect(try loadedListing(visibleResult.state).entries.map(\.name) == [
      "node_modules", ".env", "Package.swift",
    ])
  }

  @Test
  func sortsDirectoriesAndPackagesBeforeFilesUsingLocalizedOrder() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.write("10-file.txt", contents: "ten")
    try directory.write("2-file.txt", contents: "two")
    try directory.mkdir("20-folder")
    try directory.mkdir("3-folder")
    try directory.mkdir("1-App.app")
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url))

    #expect(try loadedListing(result.state).entries.map(\.name) == [
      "1-App.app", "3-folder", "20-folder", "2-file.txt", "10-file.txt",
    ])
  }

  @Test
  func missingDirectoryReturnsUnavailableState() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    let missing = directory.url.appendingPathComponent("Missing", isDirectory: true)
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url, directory: missing))

    #expect(result.state == .unavailable(.missing))
    #expect(result.diagnostics.resultState == .unavailable)
  }

  @Test(arguments: [
    ("ssh://example.com/project", "/tmp/project"),
    ("sftp://example.com/project", "/tmp/project"),
    ("user@example.com:/project", "/tmp/project"),
    ("/tmp/project", "github.com:owner/repo"),
  ])
  func remoteLikeRawPathsReturnRemoteUnavailable(rootPath: String, directoryPath: String) async {
    let service = LocalFileTreeService()

    let result = await service.list(
      Self.rawRequest(rootPath: rootPath, directoryPath: directoryPath, requestID: "remote")
    )

    #expect(result.identity == nil)
    #expect(result.state == .unavailable(.remoteUnavailable))
    #expect(result.diagnostics.resultState == .unavailable)
  }

  @Test
  func rawRequestDiagnosticsRedactSensitivePathPayloads() async {
    let service = LocalFileTreeService()

    let result = await service.list(
      Self.rawRequest(
        rootPath: "ssh://user:secret-root-password@example.com/project?api_key=secret-root-token",
        directoryPath: "/tmp/project/password=secret-directory-password",
        requestID: "sensitive"
      )
    )

    #expect(result.diagnostics.rootPath.contains("secret-root-password") == false)
    #expect(result.diagnostics.rootPath.contains("secret-root-token") == false)
    #expect(result.diagnostics.directoryPath.contains("secret-directory-password") == false)
    #expect(result.diagnostics.rootPath.contains("[redacted]"))
    #expect(result.diagnostics.directoryPath.contains("[redacted]"))

    let scpLikeResult = await service.list(
      Self.rawRequest(
        rootPath: "user:secret-scp-password@example.com:/project",
        directoryPath: "/tmp/project",
        requestID: "scp-sensitive"
      )
    )

    #expect(scpLikeResult.diagnostics.rootPath.contains("secret-scp-password") == false)
    #expect(scpLikeResult.diagnostics.rootPath.contains("[redacted]"))
  }

  @Test
  func rawRequestDiagnosticsBoundVeryLongPathPayloads() async {
    let service = LocalFileTreeService()
    let longPath = "/tmp/" + String(repeating: "a", count: 2_000)

    let result = await service.list(
      Self.rawRequest(rootPath: longPath, directoryPath: longPath, requestID: "long")
    )

    #expect(result.diagnostics.rootPath.count <= LocalFileTreeDiagnostics.maxPathLength)
    #expect(result.diagnostics.directoryPath.count <= LocalFileTreeDiagnostics.maxPathLength)
  }

  @Test(arguments: [
    ("", "/tmp/project"),
    ("/tmp/project", ""),
    ("/tmp/pro\u{0}ject", "/tmp/project"),
    ("/tmp/project", "/tmp/pro\u{0}ject"),
    ("relative/project", "/tmp/project"),
    ("/tmp/project", "relative/project"),
    ("file:///tmp/project", "/tmp/project"),
  ])
  func invalidRawPathsReturnInvalidPath(rootPath: String, directoryPath: String) async {
    let service = LocalFileTreeService()

    let result = await service.list(
      Self.rawRequest(rootPath: rootPath, directoryPath: directoryPath, requestID: "invalid")
    )

    #expect(result.identity == nil)
    #expect(result.state == .unavailable(.invalidPath))
  }

  @Test
  func lexicalOutsideRootRawPathReturnsOutsideRoot() async throws {
    let root = try FileTreeTemporaryDirectory()
    let outside = try FileTreeTemporaryDirectory()
    defer { try? root.remove() }
    defer { try? outside.remove() }
    let service = LocalFileTreeService()

    let result = await service.list(
      Self.rawRequest(rootPath: root.url.path, directoryPath: outside.url.path, requestID: "outside")
    )

    #expect(result.identity == nil)
    #expect(result.state == .unavailable(.outsideRoot))
  }

  @Test
  func unreadableDirectoryReturnsUnavailableState() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    let unreadable = directory.url.appendingPathComponent("Unreadable", isDirectory: true)
    try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
    guard FileManager.default.isReadableFile(atPath: unreadable.path) == false else {
      return
    }
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url, directory: unreadable))

    #expect(result.state == .unavailable(.unreadable))
  }

  @Test
  func nonDirectoryReturnsUnavailableState() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    let file = try directory.write("README.md", contents: "readme")
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url, directory: file))

    #expect(result.state == .unavailable(.notDirectory))
  }

  @Test
  func symlinkDirectoryEscapingRootReturnsOutsideRoot() async throws {
    let root = try FileTreeTemporaryDirectory()
    let outside = try FileTreeTemporaryDirectory()
    defer { try? root.remove() }
    defer { try? outside.remove() }
    try outside.mkdir("External")
    try root.symlink("External", destinationURL: outside.url.appendingPathComponent("External"))
    let linkedDirectory = root.url.appendingPathComponent("External", isDirectory: true)
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: root.url, directory: linkedDirectory))

    #expect(result.state == .unavailable(.outsideRoot))
  }

  @Test
  func capsDirectoryRowsWithBoundedEnumerationSentinel() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    for index in 0..<2_005 {
      try directory.write(String(format: "file-%04d.txt", index), contents: "\(index)")
    }
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url))

    let listing = try loadedListing(result.state)
    #expect(listing.entries.count == 2_000)
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 2_005)
    #expect(listing.rowLimit == FileTreePolicy.defaultRowLimit)
    #expect(result.diagnostics.returnedRowCount == 2_000)
    #expect(result.diagnostics.totalEntryCount == 2_005)
    #expect(result.diagnostics.isLimited)
  }

  @Test
  func filtersHiddenEntriesBeforeApplyingVisibleRowCap() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    for index in 0..<2_500 {
      try directory.write(String(format: ".hidden-%04d", index), contents: "hidden")
    }
    for index in 0..<100 {
      try directory.write(String(format: "visible-%03d.txt", index), contents: "visible")
    }
    let service = LocalFileTreeService()

    let result = await service.list(try Self.request(root: directory.url))

    let listing = try loadedListing(result.state)
    #expect(listing.entries.map(\.name) == (0..<100).map { String(format: "visible-%03d.txt", $0) })
    #expect(listing.isLimited == false)
    #expect(listing.totalEntryCount == 100)
    #expect(result.diagnostics.returnedRowCount == 100)
    #expect(result.diagnostics.totalEntryCount == 100)
    #expect(result.diagnostics.isLimited == false)
  }

  @Test
  func classifiesBoundedRawNamesBeforeApplyingVisibleRowCap() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.write("aa-late-file.txt", contents: "late")
    try directory.mkdir("ab-late-directory")
    let rawNames =
      (0..<8_002).map { String(format: "zz-%04d.txt", $0) }
      + ["aa-late-file.txt", "ab-late-directory"]
    let service = LocalFileTreeService(
      directoryEntryReader: { path, maxRawEntryCount in
        #expect(path == directory.url.path)
        #expect(maxRawEntryCount == FileTreePolicy.defaultRowLimit * 16 + 1)
        return LocalFileTreeDirectoryEntryRead(names: rawNames, reachedLimit: false)
      }
    )

    let result = await service.list(try Self.request(root: directory.url))

    let listing = try loadedListing(result.state)
    #expect(Array(listing.entries.prefix(2).map { $0.name }) == [
      "ab-late-directory", "aa-late-file.txt",
    ])
    #expect(listing.entries.contains { $0.name == "zz-0000.txt" })
    #expect(listing.entries.contains { $0.name == "zz-8001.txt" } == false)
    #expect(listing.entries.count == 2_000)
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 8_004)
  }

  @Test
  func appliesDirectoryFirstRowCapAfterClassifyingBoundedRawScan() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    let fileNames = (0..<8_001).map { String(format: "aa-file-%04d.txt", $0) }
    for fileName in fileNames {
      try directory.write(fileName, contents: "file")
    }
    try directory.mkdir("zz-directory-a")
    try directory.mkdir("zz-directory-b")
    let rawNames = fileNames + ["zz-directory-a", "zz-directory-b"]
    let service = LocalFileTreeService(
      directoryEntryReader: { path, maxRawEntryCount in
        #expect(path == directory.url.path)
        #expect(maxRawEntryCount == FileTreePolicy.defaultRowLimit * 16 + 1)
        return LocalFileTreeDirectoryEntryRead(names: rawNames, reachedLimit: false)
      }
    )

    let result = await service.list(try Self.request(root: directory.url))

    let listing = try loadedListing(result.state)
    #expect(Array(listing.entries.prefix(2).map(\.name)) == [
      "zz-directory-a", "zz-directory-b",
    ])
    #expect(listing.entries.count == 2_000)
    #expect(listing.isLimited)
    #expect(listing.totalEntryCount == 8_003)
  }

  @Test
  func listingWorkRunsOffMainThreadWhenCalledFromMainActor() async throws {
    let directory = try FileTreeTemporaryDirectory()
    defer { try? directory.remove() }
    try directory.write("README.md", contents: "readme")
    let service = LocalFileTreeService()

    let result = try await MainActor.run {
      Task {
        await service.list(try Self.request(root: directory.url, requestID: "main-actor"))
      }
    }.value

    #expect(try loadedListing(result.state).entries.map(\.name) == ["README.md"])
    #expect(result.diagnostics.executedOnMainThread == false)
  }

  private static func request(
    root: URL,
    directory: URL? = nil,
    filters: FileTreeFilters = FileTreeFilters(),
    requestID: FileTreeRequestID = "request"
  ) throws -> LocalFileTreeListRequest {
    LocalFileTreeListRequest(
      identity: try FileTreeRequestIdentity(
        workspaceID: "workspace",
        workspaceTabID: "tab",
        panelMode: .files,
        rootPath: root.path,
        directoryPath: (directory ?? root).path,
        sourcePaneContentID: "pane",
        contextGeneration: .initial,
        requestID: requestID
      ),
      filters: filters
    )
  }

  private static func rawRequest(
    rootPath: String,
    directoryPath: String,
    requestID: FileTreeRequestID
  ) -> LocalFileTreeListRequest {
    LocalFileTreeListRequest(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      panelMode: .files,
      rootPath: rootPath,
      directoryPath: directoryPath,
      sourcePaneContentID: "pane",
      contextGeneration: .initial,
      requestID: requestID
    )
  }
}

private func loadedListing(_ state: FileTreeDirectoryState) throws -> FileTreeDirectoryListing {
  guard case .loaded(let listing, _) = state else {
    Issue.record("Expected loaded state, got \(state)")
    throw FileTreeServiceTestFailure.unexpectedState
  }
  return listing
}

private enum FileTreeServiceTestFailure: Error {
  case unexpectedState
}

private extension Array where Element == FileTreeEntry {
  func associateByName() -> [String: FileTreeEntry] {
    Dictionary(uniqueKeysWithValues: map { ($0.name, $0) })
  }
}

private struct FileTreeTemporaryDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-file-tree-\(UUID().uuidString)", isDirectory: true)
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

  func symlink(_ relativePath: String, destination: String) throws {
    try FileManager.default.createSymbolicLink(
      atPath: url.appendingPathComponent(relativePath).path,
      withDestinationPath: destination
    )
  }

  func symlink(_ relativePath: String, destinationURL: URL) throws {
    try FileManager.default.createSymbolicLink(
      at: url.appendingPathComponent(relativePath),
      withDestinationURL: destinationURL
    )
  }

  func fifo(_ relativePath: String) throws {
    let path = url.appendingPathComponent(relativePath).path
    guard mkfifo(path, 0o600) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func remove() throws {
    try FileManager.default.removeItem(at: url)
  }
}
