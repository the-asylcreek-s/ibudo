import AppKit
import Foundation
import IbudoCore
import IbudoServices
import UniformTypeIdentifiers

struct ServerFilePreviewService: Sendable {
  let service: ServerFilesService
  var limits = LocalFilePreviewLimits()

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    let location = request.identity.location
    var resolution: FilePreviewResolution = .unreadable
    var content: LocalFilePreviewContent = .empty
    var byteCount: Int?
    var contentRevision: String?
    var unanswered = false
    do {
      guard let local = location.local else { throw ServerServiceError.invalidResponse }
      let owner = try await service.identity()
      let root = local.rootPath ?? "/"
      let stat = try await service.stat(root: root, path: local.path, identity: owner)
      byteCount = stat.size
      if stat.kind == "directory" {
        resolution = .directory
      } else {
        let loaded = try await loadContent(
          root: root, path: local.path, owner: owner, request: request)
        resolution = loaded.0
        content = loaded.1
        byteCount = loaded.2
        contentRevision = loaded.3
      }
    } catch ServerServiceError.remote(let code, _) {
      resolution = code == "not_found" ? .missing : .unreadable
    } catch {
      resolution = .unreadable
      unanswered = true
    }
    return FilePreviewRuntimeLoadResult(
      request: request, resolution: resolution,
      metadata: FilePreviewPersistedMetadata(
        displayName: (location.path as NSString).lastPathComponent,
        detectedType: resolution.detectedType, byteCount: byteCount,
        contentTypeIdentifier: UTType(filenameExtension: (location.path as NSString).pathExtension)?
          .identifier),
      content: content, contentRevision: contentRevision, unanswered: unanswered)
  }

  private func loadContent(
    root: String, path: String, owner: ServerIdentity, request: FilePreviewRuntimeLoadRequest
  ) async throws -> (FilePreviewResolution, LocalFilePreviewContent, Int, String) {
    // The largest read the server takes: one round trip covers most files.
    let chunkSize = ServerFilesService.maximumReadBytes
    let first = try await service.read(
      root: root, path: path, offset: 0, identity: owner, limit: chunkSize)
    let parser = LocalFilePreviewService()
    let sample = Data(first.data.prefix(limits.binarySniffByteLimit))
    let sniff: FilePreviewSniffSample
    if sample.isEmpty {
      sniff = .empty
    } else if let valid = parser.validUTF8Prefix(
      from: sample, wasCapped: first.size > sample.count),
      let text = String(data: valid, encoding: .utf8)
    {
      sniff = .text(text, byteCount: sample.count)
    } else {
      sniff = .bytes(Array(sample))
    }
    let ext = (path as NSString).pathExtension
    let resolution = FilePreviewPolicy(readLimit: .bytes(Int.max)).resolve(
      metadata: .file(byteCount: first.size, isReadable: true, pathExtension: ext), sniff: sniff)
    switch resolution {
    case .text:
      var bytes = Data(first.data.prefix(limits.textReadByteLimit))
      try await readPipelined(
        start: bytes.count, end: min(first.size, limits.textReadByteLimit), chunkSize: chunkSize,
        read: { offset, count in
          try await chunk(
            root: root, path: path, offset: offset, first: first, owner: owner, limit: count
          ).data
        },
        consume: { bytes.append($0) })
      guard let valid = parser.validUTF8Prefix(from: bytes, wasCapped: first.size > bytes.count),
        let text = String(data: valid, encoding: .utf8)
      else { return (.binary, .empty, first.size, first.revision) }
      let textContent = LocalFilePreviewTextContent(
        text: text, totalByteCount: first.size,
        loadedByteCount: valid.count, lineLimit: limits.textLineLimit)
      let availability: FilePreviewTextAvailability =
        textContent.isByteTruncated || textContent.isLineTruncated
        ? .truncated(availableBytes: valid.count, totalBytes: first.size) : .complete
      return (.text(availability), .text(textContent), first.size, first.revision)
    case .image where first.size > limits.imageByteLimit:
      return (
        .oversized(byteCount: first.size, limit: limits.imageByteLimit), .empty, first.size,
        first.revision
      )
    case .quickLookCandidate where first.size > limits.quickLookByteLimit:
      return (
        .oversized(byteCount: first.size, limit: limits.quickLookByteLimit), .empty, first.size,
        first.revision
      )
    case .image, .quickLookCandidate:
      let staged = try request.scratchTicket.stage(
        root: FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-file-preview"),
        pathExtension: ext)
      let handle = try FileHandle(forWritingTo: staged.url)
      defer { try? handle.close() }
      try handle.write(contentsOf: first.data)
      try await readPipelined(
        start: first.data.count, end: first.size, chunkSize: chunkSize,
        read: { offset, _ in
          try await chunk(
            root: root, path: path, offset: offset, first: first, owner: owner, limit: chunkSize
          ).data
        },
        consume: { try handle.write(contentsOf: $0) })
      try handle.close()
      try Task.checkCancellation()
      let lease = try staged.commit()
      if case .image(let kind) = resolution {
        let image = NSImage(contentsOf: lease.url)
        return (
          resolution,
          .image(
            .init(
              url: lease.url, kind: kind, image: image,
              pixelWidth: image.map { Int($0.size.width.rounded()) },
              pixelHeight: image.map { Int($0.size.height.rounded()) }, resourceLease: lease)),
          first.size, first.revision
        )
      }
      return (
        resolution, .nativeDocument(.init(url: lease.url, resourceLease: lease)), first.size,
        first.revision
      )
    default: return (resolution, .empty, first.size, first.revision)
    }
  }

  private func chunk(
    root: String, path: String, offset: Int, first: ServerFilesService.Chunk,
    owner: ServerIdentity, limit: Int
  ) async throws -> ServerFilesService.Chunk {
    try Task.checkCancellation()
    let next = try await service.read(
      root: root, path: path, offset: offset,
      revision: first.revision, identity: owner, limit: limit)
    guard next.size == first.size else { throw ServerServiceError.invalidResponse }
    return next
  }
}
