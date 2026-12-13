import AppKit
import CoreServices
import Foundation
import IbudoCore
import OSLog

@MainActor
struct RemoteFilePreviewContentLoader {
  let limits: LocalFilePreviewLimits
  let cacheRoot: URL

  func load(
    _ request: FilePreviewRuntimeLoadRequest,
    location: RemoteFileLocation, binding: RemoteFilePreviewRuntime.Binding
  ) async throws -> (FilePreviewResolution, Int, LocalFilePreviewContent) {
    let first = try await read(request, location: location, binding: binding, offset: 0)
    guard first.kind == .file, let data = first.data, let revision = first.revision else {
      throw SSHRemoteFilesError.protocolFailure
    }
    let byteCount = Int(clamping: first.size)
    let sample = Data(data.prefix(limits.binarySniffByteLimit))
    let textService = LocalFilePreviewService(limits: limits)
    let sniff: FilePreviewSniffSample
    if sample.isEmpty {
      sniff = .empty
    } else if let decoded = textService.validUTF8Text(
      from: sample, wasCapped: byteCount > sample.count)
    {
      sniff = .text(decoded.text, byteCount: sample.count)
    } else {
      sniff = .bytes(Array(sample))
    }
    let pathExtension = (location.path as NSString).pathExtension
    let resolution = FilePreviewPolicy(readLimit: .bytes(Int.max)).resolve(
      metadata: .file(
        byteCount: byteCount, isReadable: true,
        pathExtension: pathExtension.isEmpty ? nil : pathExtension), sniff: sniff)
    switch resolution {
    case .text:
      var bytes = Data(data.prefix(limits.textReadByteLimit))
      while bytes.count < min(byteCount, limits.textReadByteLimit) {
        let next = try await read(
          request, location: location, binding: binding, offset: Int64(bytes.count),
          revision: revision, size: first.size,
          maxBytes: min(
            SSHRemoteFilesLimits.maximumReadBytes, limits.textReadByteLimit - bytes.count))
        bytes.append(next.data!)
      }
      let limits = self.limits
      let decodedContent = await Self.decodeText(
        bytes, byteCount: byteCount, limits: limits)
      guard let (decoded, content) = decodedContent else { return (.binary, byteCount, .empty) }
      let availability: FilePreviewTextAvailability =
        content.isByteTruncated || content.isLineTruncated
        ? .truncated(availableBytes: decoded.byteCount, totalBytes: byteCount) : .complete
      return (.text(availability), byteCount, .text(content))
    case .image where byteCount > limits.imageByteLimit:
      return (.oversized(byteCount: byteCount, limit: limits.imageByteLimit), byteCount, .empty)
    case .quickLookCandidate where byteCount > limits.quickLookByteLimit:
      return (.oversized(byteCount: byteCount, limit: limits.quickLookByteLimit), byteCount, .empty)
    case .image, .quickLookCandidate:
      let byteLimit = resolution == .quickLookCandidate
        ? limits.quickLookByteLimit : limits.imageByteLimit
      guard data.count <= byteLimit else {
        return (.oversized(byteCount: data.count, limit: byteLimit), data.count, .empty)
      }
      let writer = try await RemotePreviewFileWriter.open(
        cacheRoot: cacheRoot, pathExtension: pathExtension, initialChunk: data)
      var offset = Int64(data.count)
      do {
        while offset < first.size {
          let next = try await read(
            request, location: location, binding: binding, offset: offset,
            revision: revision, size: first.size)
          guard next.data!.count <= byteLimit - Int(offset) else {
            await writer.close()
            let received = Int(offset) + next.data!.count
            return (.oversized(byteCount: received, limit: byteLimit), received, .empty)
          }
          try await writer.write(next.data!)
          offset += Int64(next.data!.count)
        }
        try Task.checkCancellation()
        guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
        if case .image(let kind) = resolution {
          let (lease, image, width, height) = try await writer.finishImage(source: location)
          try Task.checkCancellation()
          guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
          return (
            resolution, byteCount,
            .image(
              .init(
                url: lease.url, kind: kind, image: image,
                pixelWidth: width, pixelHeight: height, resourceLease: lease))
          )
        }
        let lease = try await writer.finishDocument(source: location)
        try Task.checkCancellation()
        guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
        return (resolution, byteCount, .nativeDocument(.init(url: lease.url, resourceLease: lease)))
      } catch {
        await writer.close()
        throw error
      }
    default:
      return (resolution, byteCount, .empty)
    }
  }

  /// UTF-8 validation and line splitting run off the main actor.
  private nonisolated static func decodeText(
    _ bytes: Data, byteCount: Int, limits: LocalFilePreviewLimits
  ) async -> ((text: String, byteCount: Int), LocalFilePreviewTextContent)? {
    guard
      let decoded = LocalFilePreviewService(limits: limits).validUTF8Text(
        from: bytes, wasCapped: byteCount > bytes.count)
    else { return nil }
    let content = LocalFilePreviewTextContent(
      text: decoded.text, totalByteCount: byteCount, loadedByteCount: decoded.byteCount,
      lineLimit: limits.textLineLimit)
    return (decoded, content)
  }

  private func read(
    _ request: FilePreviewRuntimeLoadRequest, location: RemoteFileLocation,
    binding: RemoteFilePreviewRuntime.Binding, offset: Int64,
    revision: String? = nil, size: Int64? = nil,
    maxBytes: Int = SSHRemoteFilesLimits.maximumReadBytes
  ) async throws -> SSHRemoteFileRead {
    try Task.checkCancellation()
    guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
    let rpc = try SSHRemoteFilesRequest(
      method: .read, root: location.rootPath, path: location.path, offset: offset,
      maxBytes: maxBytes, encoding: .base64, expectedRevision: revision)
    guard case .read(let chunk) = try await binding.reader(request, rpc),
      let data = chunk.data, let receivedRevision = chunk.revision,
      chunk.offset == offset, data.count <= maxBytes,
      chunk.size >= offset, Int64(data.count) <= chunk.size - offset,
      chunk.hasMore == (offset + Int64(data.count) < chunk.size),
      !data.isEmpty || !chunk.hasMore
    else { throw SSHRemoteFilesError.protocolFailure }
    try Task.checkCancellation()
    guard binding.isCurrent() else { throw SSHRemoteFilesError.staleContext }
    guard revision == nil || revision == receivedRevision,
      size == nil || size == chunk.size
    else { throw SSHRemoteFilesError.readFailure(.fileChanged) }
    return chunk
  }
}

/// Runs temp-file creation, chunk disk writes, quarantine xattr, and `NSImage` decode off `@MainActor`
/// while `RemoteFilePreviewContentLoader` keeps RPC/staleness coordination serialized on `@MainActor`.
private actor RemotePreviewFileWriter {
  private let lease: FilePreviewResourceLease
  private var handle: FileHandle?

  private init(lease: FilePreviewResourceLease, handle: FileHandle) {
    self.lease = lease
    self.handle = handle
  }

  static func open(
    cacheRoot: URL, pathExtension: String, initialChunk: Data
  ) throws -> RemotePreviewFileWriter {
    let lease = try makeResource(cacheRoot: cacheRoot, pathExtension: pathExtension)
    let handle = try FileHandle(forWritingTo: lease.url)
    do {
      try handle.write(contentsOf: initialChunk)
    } catch {
      try? handle.close()
      throw error
    }
    return RemotePreviewFileWriter(lease: lease, handle: handle)
  }

  func write(_ data: Data) throws {
    guard let handle else { throw SSHRemoteFilesError.unavailable }
    try handle.write(contentsOf: data)
  }

  func finishDocument(source: RemoteFileLocation) throws -> FilePreviewResourceLease {
    try closeAndQuarantine(source: source)
    return lease
  }

  func finishImage(
    source: RemoteFileLocation
  ) throws -> (FilePreviewResourceLease, NSImage?, Int?, Int?) {
    try closeAndQuarantine(source: source)
    let image = NSImage(contentsOf: lease.url)
    return (
      lease, image,
      image.map { Int($0.size.width.rounded()) },
      image.map { Int($0.size.height.rounded()) }
    )
  }

  func close() {
    try? handle?.close()
    handle = nil
  }

  private func closeAndQuarantine(source: RemoteFileLocation) throws {
    if let handle {
      try handle.close()
      self.handle = nil
    }
    try Self.applyQuarantine(to: lease.url, source: source)
  }

  // Never hand remote bytes to an opener without quarantine; the lease removes the file.
  private static func applyQuarantine(to file: URL, source: RemoteFileLocation) throws {
    var origin = URLComponents()
    origin.scheme = "ssh"
    origin.host = source.launchIdentity.address
    origin.path = source.path

    var properties: [String: Any] = [
      kLSQuarantineAgentNameKey as String: "Ibudo",
      kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload,
    ]
    properties[kLSQuarantineOriginURLKey as String] = origin.url
    var values = URLResourceValues()
    values.quarantineProperties = properties
    var url = file
    do {
      try url.setResourceValues(values)
    } catch {
      Logger(subsystem: "com.ibudo.app", category: "ssh-files")
        .warning("Could not quarantine SSH preview (error \((error as NSError).code)).")
      throw error
    }
  }

  private static func makeResource(
    cacheRoot: URL, pathExtension: String
  ) throws -> FilePreviewResourceLease {
    let directory = cacheRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent("preview")
      .appendingPathExtension(pathExtension)
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else {
      try? FileManager.default.removeItem(at: directory)
      throw SSHRemoteFilesError.unavailable
    }
    return FilePreviewResourceLease(url: url) {
      try? FileManager.default.removeItem(at: directory)
    }
  }
}
