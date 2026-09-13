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
        guard Set(object.keys) == ["code"], let code = object["code"] as? String,
          let failure = SSHRemoteFilesReadError(rawValue: code)
        else { throw SSHRemoteFilesError.protocolFailure }
        throw SSHRemoteFilesError.readFailure(failure)
      }
      guard frame.messageKind == .response else { throw SSHRemoteFilesError.protocolFailure }
      let decoder = JSONDecoder()
      switch request.method {
      case .list:
        guard Set(object.keys) == ["entries"], let entries = object["entries"] as? [[String: Any]],
          entries.count <= SSHRemoteFilesLimits.maximumEntries,
          entries.allSatisfy({ Set($0.keys) == ["name", "kind", "size"] })
        else { throw SSHRemoteFilesError.protocolFailure }
        struct Listing: Decodable { let entries: [SSHRemoteFileEntry] }
        let listing = try decoder.decode(Listing.self, from: frame.payload)
        var names: Set<Data> = []
        for entry in listing.entries {
          let path = request.path == "/" ? "/" + entry.name : request.path + "/" + entry.name
          guard !entry.name.contains("/"), SSHRemoteFilesRequest.isValidPath(path),
            entry.size >= 0, names.insert(Data(entry.name.utf8)).inserted
          else { throw SSHRemoteFilesError.protocolFailure }
        }
        return .list(listing.entries)
      case .stat:
        guard Set(object.keys) == ["kind", "size"] else {
          throw SSHRemoteFilesError.protocolFailure
        }
        let metadata = try decoder.decode(SSHRemoteFileMetadata.self, from: frame.payload)
        guard metadata.size >= 0 else { throw SSHRemoteFilesError.protocolFailure }
        return .stat(metadata)
      case .read:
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
}
