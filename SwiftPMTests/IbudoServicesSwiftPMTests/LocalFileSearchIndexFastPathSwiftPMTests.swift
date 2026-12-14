import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("LocalFileSearchIndexFastPathSwiftPMTests")
struct LocalFileSearchIndexFastPathSwiftPMTests {
  @Test
  func realSymlinksLeavingTheRootAreRejectedAndContainedOnesKept() async throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-fast-path-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("root", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
    try Data("in".utf8).write(to: root.appendingPathComponent("inside.txt"))
    try Data("nested".utf8).write(to: root.appendingPathComponent("sub/nested.txt"))
    try fileManager.createSymbolicLink(
      atPath: root.appendingPathComponent("link-to-outside-file").path,
      withDestinationPath: outside.appendingPathComponent("secret.txt").path)
    try fileManager.createSymbolicLink(
      atPath: root.appendingPathComponent("link-to-outside-dir").path,
      withDestinationPath: outside.path)
    try fileManager.createSymbolicLink(
      atPath: root.appendingPathComponent("sub/link-above-root").path, withDestinationPath: "../..")
    try fileManager.createSymbolicLink(
      atPath: root.appendingPathComponent("link-inside").path, withDestinationPath: "inside.txt")
    try fileManager.createSymbolicLink(
      atPath: root.appendingPathComponent("broken").path, withDestinationPath: "missing.txt")

    let result = await LocalFileSearchIndexService(globalIgnoreFile: "/nonexistent/ignore")
      .rebuild(try Self.request(rootPath: root.path))

    #expect(
      Set(result.records.map(\.relativePath))
        == ["inside.txt", "link-inside", "sub", "sub/nested.txt"])
    #expect(result.records.first { $0.relativePath == "link-inside" }?.kind == .symlink)
    #expect(result.summary.skippedCount == 4)
  }

  @Test
  func ignoredEntriesAreDroppedBeforeAnyStatWhenReaddirReportsTheirType() async throws {
    let fileSystem = TypedFileSearchFileSystem()
    fileSystem.directories["/p"] = [
      ("keep.txt", .file), ("debug.log", .file), ("out", .directory), ("link", .symbolicLink),
    ]
    fileSystem.files["/p/keep.txt"] = .file
    fileSystem.files["/p/link"] = .symlink
    fileSystem.texts["/p/.gitignore"] = "*.log\nout/\n"
    fileSystem.files["/p/.git"] = .directory
    let service = LocalFileSearchIndexService(fileSystem: fileSystem, globalIgnoreFile: "/nonexistent")

    let result = await service.rebuild(try Self.request(rootPath: "/p"))

    #expect(Set(result.records.map(\.basename)) == ["keep.txt", "link"])
    #expect(fileSystem.statRequests.sorted() == ["/p", "/p/keep.txt", "/p/link"])
    // The symlink resolves inside the root, and the root is resolved once, not once per entry.
    #expect(fileSystem.resolveRequests.sorted() == ["/p", "/p/link"])
  }

  private static func request(rootPath: String) throws -> LocalFileSearchIndexRequest {
    LocalFileSearchIndexRequest(
      rootIdentity: try FileSearchRootIdentity(
        workspaceID: "workspace", workspaceTabID: "tab", rootPath: rootPath,
        sourcePaneContentID: "pane"))
  }
}

/// Reports entry types like `readdir` does and records every stat and path resolution.
private final class TypedFileSearchFileSystem: LocalFileSearchFileSystem, @unchecked Sendable {
  var directories: [String: [(name: String, kind: LocalFileSearchChildKind)]] = [:]
  var files: [String: Node] = [:]
  var texts: [String: String] = [:]
  private let lock = NSLock()
  private var stats: [String] = []
  private var resolves: [String] = []

  enum Node {
    case file, directory, symlink
  }

  var statRequests: [String] { lock.withLock { stats } }
  var resolveRequests: [String] { lock.withLock { resolves } }

  func fileInfo(at path: String) throws -> LocalFileSearchFileInfo? {
    lock.withLock { stats.append(path) }
    let kind: FileTreeEntryKind
    if path == "/p" {
      kind = .directory
    } else {
      switch files[path] {
      case .file: kind = .file
      case .directory: kind = .directory
      case .symlink: kind = .symlink
      case nil: return nil
      }
    }
    return LocalFileSearchFileInfo(path: path, kind: kind, byteSize: kind == .file ? 1 : nil)
  }

  func visitChildNames(
    at directoryPath: String, _ visitor: (_ childName: String) throws -> Bool
  ) throws {
    Issue.record("A typed file system must be walked with visitChildren")
  }

  func visitChildren(
    at directoryPath: String,
    _ visitor: (_ childName: String, _ kind: LocalFileSearchChildKind?) throws -> Bool
  ) throws {
    for child in directories[directoryPath, default: []] {
      guard try visitor(child.name, child.kind) else { return }
    }
  }

  func resolvedPath(for path: String) -> String {
    lock.withLock { resolves.append(path) }
    return path
  }

  func pathExists(_ path: String) -> Bool { files[path] != nil }

  func readTextFile(at path: String) -> String? { texts[path] }
}
