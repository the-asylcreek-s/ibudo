import Foundation

extension SSHRemoteFilesResponse {
  public static func decode(
    frame: RemoteCapabilityFrame, for request: SSHRemoteFilesRequest
  ) throws -> Self {
    guard frame.protocolVersion == 1, frame.channel == .filesystem, frame.sequence == 1,
      !frame.payload.isEmpty, frame.payload.count <= SSHRemoteFilesLimits.maximumPayloadBytes
    else { throw SSHRemoteFilesError.protocolFailure }
    do {
      guard try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(frame.payload),
        let object = try JSONSerialization.jsonObject(with: frame.payload) as? [String: Any]
      else { throw SSHRemoteFilesError.protocolFailure }
      if frame.messageKind == .error {
        guard Set(object.keys) == ["code"], let code = object["code"] as? String else {
          throw SSHRemoteFilesError.protocolFailure
        }
        // An older helper does not know the method; a reconnect installs the current one.
        if request.method == .resolve || request.method == .mkdir, code == "unsupported_method" {
          throw SSHRemoteFilesError.unavailable
        }
        guard let failure = SSHRemoteFilesReadError(rawValue: code) else {
          throw SSHRemoteFilesError.protocolFailure
        }
        throw SSHRemoteFilesError.readFailure(failure)
      }
      guard frame.messageKind == .response else { throw SSHRemoteFilesError.protocolFailure }
      let decoder = JSONDecoder()
      switch request.method {
      case .list:
        let keys = Set(object.keys).subtracting(["omitted"])
        guard keys == ["entries"] || keys == ["entries", "truncated", "total"],
          let entries = object["entries"] as? [[String: Any]],
          entries.count <= SSHRemoteFilesLimits.maximumEntries,
          entries.allSatisfy({
            let entryKeys = Set($0.keys)
            return entryKeys == ["name", "kind", "size"]
              || entryKeys == ["name", "kind", "size", "modified"]
          })
        else { throw SSHRemoteFilesError.protocolFailure }
        struct Listing: Decodable {
          let entries: [SSHRemoteFileEntry]
          let truncated: Bool?
          let total: Int?
          let omitted: [String]?
        }
        let listing = try decoder.decode(Listing.self, from: frame.payload)
        var names: Set<Data> = []
        for entry in listing.entries {
          let path = request.path == "/" ? "/" + entry.name : request.path + "/" + entry.name
          guard !entry.name.contains("/"), SSHRemoteFilesRequest.isValidPath(path),
            entry.size >= 0, names.insert(Data(entry.name.utf8)).inserted
          else { throw SSHRemoteFilesError.protocolFailure }
        }
        if listing.truncated == true {
          guard let total = listing.total, total >= listing.entries.count else {
            throw SSHRemoteFilesError.protocolFailure
          }
          return .truncatedList(listing.entries, total: total)
        }
        return .list(listing.entries, omitted: listing.omitted ?? [])
      case .resolve:
        guard Set(object.keys) == ["path", "kind"] else { throw SSHRemoteFilesError.protocolFailure }
        struct Resolved: Decodable {
          let path: String
          let kind: SSHRemoteFileKind
        }
        let resolved = try decoder.decode(Resolved.self, from: frame.payload)
        guard SSHRemoteFilesRequest.isValidPath(resolved.path), resolved.kind != .symlink else {
          throw SSHRemoteFilesError.protocolFailure
        }
        return .resolve(path: resolved.path, kind: resolved.kind)
      case .stat, .mkdir:
        guard Set(object.keys) == ["kind", "size"] else {
          throw SSHRemoteFilesError.protocolFailure
        }
        let metadata = try decoder.decode(SSHRemoteFileMetadata.self, from: frame.payload)
        guard metadata.size >= 0 else { throw SSHRemoteFilesError.protocolFailure }
        return .stat(metadata)
      case .read:
        if request.encoding == .base64 {
          return try decodeByteRead(object: object, payload: frame.payload, request: request)
        }
        guard Set(object.keys) == ["kind", "size", "offset", "text", "isBinary", "hasMore"]
        else { throw SSHRemoteFilesError.protocolFailure }
        let read = try decoder.decode(SSHRemoteFileRead.self, from: frame.payload)
        guard read.kind == .file, read.size >= 0, read.offset == request.offset,
          let maxBytes = request.maxBytes
        else { throw SSHRemoteFilesError.protocolFailure }
        if read.isBinary {
          guard read.text == nil else { throw SSHRemoteFilesError.protocolFailure }
        } else {
          guard let text = read.text, !text.contains("\0"), text.utf8.count <= maxBytes,
            Int64(text.utf8.count) <= max(0, read.size - read.offset),
            read.hasMore == (read.offset + Int64(text.utf8.count) < read.size),
            !read.hasMore || !text.isEmpty
          else { throw SSHRemoteFilesError.protocolFailure }
        }
        return .read(read)
      }
    } catch let error as SSHRemoteFilesError {
      throw error
    } catch {
      throw SSHRemoteFilesError.protocolFailure
    }
  }

  private static func decodeByteRead(
    object: [String: Any], payload: Data, request: SSHRemoteFilesRequest
  ) throws -> Self {
    guard Set(object.keys).subtracting(["executable"])
      == ["kind", "size", "offset", "encoding", "data", "revision", "hasMore"],
      let encoded = object["data"] as? String,
      let maxBytes = request.maxBytes, encoded.utf8.count <= ((maxBytes + 2) / 3) * 4
    else { throw SSHRemoteFilesError.protocolFailure }
    struct ByteRead: Decodable {
      let kind: SSHRemoteFileKind
      let size: Int64
      let offset: Int64
      let encoding: SSHRemoteFilesReadEncoding
      let data: Data
      let revision: String
      let hasMore: Bool
      let executable: Bool?
    }
    let read = try JSONDecoder().decode(ByteRead.self, from: payload)
    guard read.kind == .file, read.size >= 0, read.offset == request.offset,
      read.data.base64EncodedString() == encoded,
      read.data.count == min(maxBytes, Int(clamping: max(0, read.size - read.offset))),
      read.hasMore == (read.offset + Int64(read.data.count) < read.size),
      SSHRemoteFilesRequest.isValidRevision(read.revision)
    else { throw SSHRemoteFilesError.protocolFailure }
    if let expected = request.expectedRevision, expected != read.revision {
      throw SSHRemoteFilesError.readFailure(.fileChanged)
    }
    return .read(.init(
      kind: read.kind, size: read.size, offset: read.offset, text: nil, isBinary: false,
      hasMore: read.hasMore, data: read.data, revision: read.revision,
      isExecutable: read.executable ?? false))
  }

}
