import AppKit
import Foundation
import IbudoCore
import IbudoServices
import UniformTypeIdentifiers

@testable import IbudoAppShell

/// Test-only readers that serve the files runtime straight from disk, as the owner's server would.
/// They ignore search budgets and `.gitignore`, and never emit watch events.
extension FilesRuntimeServices {
  static var localFixture: Self { diskFixture(server: nil) }

  /// `localFixture` with a change feed that never reports, as a server-backed index has: the index
  /// counts as kept current, so a new palette session does not rescan it.
  static var localFixtureWithFeed: Self {
    let base = diskFixture(server: nil)
    return Self(
      preview: base.preview, tree: base.tree,
      index: { request in
        var result = await base.index(request)
        result.feed = FileSearchIndexFeedToken(generation: "fixture", cursor: 0)
        return result
      },
      watch: base.watch, server: nil,
      indexChanges: { _, _ in
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
      })
  }

  /// The services production assembles, with the owner's server attached for its own reads.
  static func serverBackedFixture(server: ServerFilesService) -> Self {
    diskFixture(server: server)
  }

  private static func diskFixture(server: ServerFilesService?) -> Self {
    Self(
      preview: { await DiskFixtureReaders.load($0) },
      tree: { await DiskFixtureReaders.list($0) },
      index: { await DiskFixtureReaders.rebuild($0) },
      watch: { await LocalFileWatchService(source: InertLocalFileWatchSource()).startWatching($0) },
      server: server)
  }
}

/// A watch source whose stream never emits.
struct InertLocalFileWatchSource: LocalFileWatchSource {
  func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    AsyncStream { _ in }
  }
}

private enum DiskFixtureReaders {
  static func list(_ request: LocalFileTreeListRequest) async -> LocalFileTreeListResult {
    await Task.detached { listSynchronously(request) }.value
  }

  static func rebuild(_ request: LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult {
    await Task.detached { rebuildSynchronously(request) }.value
  }

  static func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    await Task.detached { loadSynchronously(request) }.value
  }

  // MARK: Tree

  private static func listSynchronously(_ request: LocalFileTreeListRequest) -> LocalFileTreeListResult {
    guard let root = try? FileTreePolicy.validateLocalAbsolutePath(request.rootPath),
      let path = try? FileTreePolicy.validateLocalAbsolutePath(request.directoryPath),
      (try? FileTreePolicy.isLexicallyContained(path: path, root: root)) == true,
      let identity = try? FileTreeRequestIdentity(
        workspaceID: request.workspaceID, workspaceTabID: request.workspaceTabID,
        panelMode: request.panelMode, rootPath: root, directoryPath: path,
        sourcePaneContentID: request.sourcePaneContentID,
        contextGeneration: request.contextGeneration, requestID: request.requestID)
    else { return treeResult(request, nil, .unavailable(.invalidPath)) }
    var isDirectory = ObjCBool(false)
    let manager = FileManager.default
    guard manager.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return treeResult(request, identity, .unavailable(.missing))
    }
    guard isDirectory.boolValue else { return treeResult(request, identity, .unavailable(.notDirectory)) }
    guard manager.isReadableFile(atPath: path),
      let names = try? manager.contentsOfDirectory(atPath: path)
    else { return treeResult(request, identity, .unavailable(.unreadable)) }
    let entries = names.compactMap { name -> FileTreeEntry? in
      let url = URL(fileURLWithPath: path).appendingPathComponent(name)
      let values = try? url.resourceValues(forKeys: [
        .contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
      ])
      let kind: FileTreeEntryKind =
        values?.isSymbolicLink == true
        ? .symlink
        : values?.isDirectory == true
          ? (packageExtensions.contains(url.pathExtension.lowercased()) ? .package : .directory)
          : values?.isRegularFile == true ? .file : .unknown
      return try? FileTreeEntry(
        rootPath: root, absolutePath: url.path, kind: kind,
        byteSize: kind == .file ? values?.fileSize : nil,
        modificationDate: values?.contentModificationDate)
    }
    let listing = FileTreePolicy.prepareListing(entries: entries, filters: request.filters)
    return treeResult(request, identity, .loaded(listing, identity), listing: listing)
  }

  private static func treeResult(
    _ request: LocalFileTreeListRequest, _ identity: FileTreeRequestIdentity?,
    _ state: FileTreeDirectoryState, listing: FileTreeDirectoryListing? = nil
  ) -> LocalFileTreeListResult {
    LocalFileTreeListResult(
      identity: identity, state: state,
      diagnostics: LocalFileTreeDiagnostics(
        request: request, returnedRowCount: listing?.entries.count ?? 0,
        totalEntryCount: listing?.totalEntryCount ?? 0,
        rowLimit: listing?.rowLimit ?? FileTreePolicy.defaultRowLimit,
        isLimited: listing?.isLimited ?? false,
        resultState: listing == nil ? .unavailable : .loaded, executedOnMainThread: false))
  }

  private static let packageExtensions: Set<String> = [
    "app", "bundle", "framework", "playground", "xcworkspace", "xcodeproj",
  ]

  // MARK: Index

  private static func rebuildSynchronously(
    _ request: LocalFileSearchIndexRequest
  ) -> LocalFileSearchIndexResult {
    guard let root = try? FileTreePolicy.validateLocalAbsolutePath(request.rootPath),
      let identity = try? FileSearchRootIdentity(
        workspaceID: request.workspaceID, workspaceTabID: request.workspaceTabID, rootPath: root,
        sourcePaneContentID: request.sourcePaneContentID, rootGeneration: request.rootGeneration,
        indexGeneration: request.indexGeneration, contentRevision: request.contentRevision)
    else { return indexResult(request, nil, [], .unavailable(.invalidPath)) }
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) else {
      return indexResult(request, identity, [], .unavailable(.missing))
    }
    guard isDirectory.boolValue else { return indexResult(request, identity, [], .failed(.notDirectory, nil)) }
    let keys: Set<URLResourceKey> = [
      .contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
    // `enumerator(atPath:)` yields paths relative to the root, so a symlinked temp root cannot skew them.
    let enumerator = FileManager.default.enumerator(atPath: root)
    var records: [FileSearchRecord] = []
    while let relativePath = enumerator?.nextObject() as? String {
      // The scanner never indexes hidden or noise entries, nor anything below them.
      let name = (relativePath as NSString).lastPathComponent
      if FileTreePolicy.isHiddenDotfile(name) || FileTreePolicy.isStaticNoiseName(name) {
        enumerator?.skipDescendants()
        continue
      }
      let path = (root == "/" ? "" : root) + "/" + relativePath
      let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys)
      let kind: FileTreeEntryKind =
        values?.isSymbolicLink == true
        ? .symlink : values?.isDirectory == true ? .directory : values?.isRegularFile == true ? .file : .unknown
      records.append(
        FileSearchRecord(
          validatedRootPath: root, absolutePath: path, relativePath: relativePath,
          basename: (relativePath as NSString).lastPathComponent, kind: kind,
          byteSize: kind == .file ? values?.fileSize : nil,
          modificationDate: values?.contentModificationDate,
          isHidden: false, isStaticNoise: false,
          generation: request.indexGeneration))
    }
    return indexResult(
      request, identity, records, .ready(FileSearchIndexSummary(indexedCount: records.count)))
  }

  private static func indexResult(
    _ request: LocalFileSearchIndexRequest, _ identity: FileSearchRootIdentity?,
    _ records: [FileSearchRecord], _ status: FileSearchIndexStatus
  ) -> LocalFileSearchIndexResult {
    let summary: FileSearchIndexSummary
    let resultState: FileSearchResultState
    switch status {
    case .ready(let value): (summary, resultState) = (value, .ready)
    case .failed: (summary, resultState) = (FileSearchIndexSummary(), .failed)
    default: (summary, resultState) = (FileSearchIndexSummary(), .unavailable)
    }
    let diagnosticRoot =
      identity
      ?? (try! FileSearchRootIdentity(
        workspaceID: request.workspaceID, workspaceTabID: request.workspaceTabID, rootPath: "/",
        sourcePaneContentID: request.sourcePaneContentID, rootGeneration: request.rootGeneration,
        indexGeneration: request.indexGeneration, contentRevision: request.contentRevision))
    return LocalFileSearchIndexResult(
      rootIdentity: identity, records: records, status: status, summary: summary,
      diagnostics: FileSearchDiagnostics(
        rootIdentity: diagnosticRoot, status: status, summary: summary, resultState: resultState,
        executedOnMainThread: false))
  }

  // MARK: Preview

  private static func loadSynchronously(_ request: FilePreviewRuntimeLoadRequest) -> FilePreviewRuntimeLoadResult {
    func result(
      _ resolution: FilePreviewResolution, byteCount: Int? = nil,
      content: LocalFilePreviewContent = .empty
    ) -> FilePreviewRuntimeLoadResult {
      let name = request.identity.location.local.map { ($0.path as NSString).lastPathComponent }
      let ext = request.identity.location.local.map { ($0.path as NSString).pathExtension } ?? ""
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: resolution,
        metadata: FilePreviewPersistedMetadata(
          displayName: name ?? "Remote file", detectedType: resolution.detectedType,
          byteCount: byteCount, contentTypeIdentifier: UTType(filenameExtension: ext)?.identifier),
        content: content)
    }
    guard let location = request.identity.location.local else { return result(.unsupported) }
    let manager = FileManager.default
    var isDirectory = ObjCBool(false)
    guard LocalFilePreviewPathValidator().resolvedPathIsContained(location) else { return result(.unreadable) }
    guard manager.fileExists(atPath: location.path, isDirectory: &isDirectory) else { return result(.missing) }
    guard !isDirectory.boolValue else { return result(.directory) }
    let url = URL(fileURLWithPath: location.path)
    guard manager.isReadableFile(atPath: location.path),
      let size = (try? manager.attributesOfItem(atPath: location.path))?[.size] as? Int,
      let handle = try? FileHandle(forReadingFrom: url)
    else { return result(.unreadable) }
    defer { try? handle.close() }

    let limits = LocalFilePreviewLimits()
    let parser = LocalFilePreviewService()
    let data = (try? handle.read(upToCount: limits.textReadByteLimit)) ?? Data()
    let head = data.prefix(limits.binarySniffByteLimit)
    let sniff: FilePreviewSniffSample
    if head.isEmpty {
      sniff = .empty
    } else if let decoded = parser.validUTF8Text(from: Data(head), wasCapped: size > head.count) {
      sniff = .text(decoded.text, byteCount: head.count)
    } else {
      sniff = .bytes(Array(head))
    }
    let resolution = FilePreviewPolicy(readLimit: .bytes(Int.max)).resolve(
      metadata: .file(
        byteCount: size, isReadable: true, pathExtension: url.pathExtension.isEmpty ? nil : url.pathExtension),
      sniff: sniff)
    switch resolution {
    case .text:
      guard let decoded = parser.validUTF8Text(from: data, wasCapped: size > data.count) else {
        return result(.binary, byteCount: size)
      }
      let content = LocalFilePreviewTextContent(
        text: decoded.text, totalByteCount: size, loadedByteCount: decoded.byteCount,
        lineLimit: limits.textLineLimit)
      let availability: FilePreviewTextAvailability =
        content.isByteTruncated || content.isLineTruncated
        ? .truncated(availableBytes: decoded.byteCount, totalBytes: size) : .complete
      return result(.text(availability), byteCount: size, content: .text(content))
    case .image(let kind):
      guard size <= limits.imageByteLimit else {
        return result(.oversized(byteCount: size, limit: limits.imageByteLimit), byteCount: size)
      }
      let image = NSImage(contentsOf: url)
      return result(
        resolution, byteCount: size,
        content: .image(
          .init(
            url: url, kind: kind, image: image, pixelWidth: image.map { Int($0.size.width.rounded()) },
            pixelHeight: image.map { Int($0.size.height.rounded()) })))
    case .quickLookCandidate:
      return result(resolution, byteCount: size, content: .nativeDocument(.init(url: url)))
    default:
      return result(resolution, byteCount: size)
    }
  }
}
