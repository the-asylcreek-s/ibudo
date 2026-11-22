import Darwin
import Foundation
import IbudoCommands
import IbudoCore

final class LocalControlDiscoveryStore {
  enum StartupError: Error, Equatable {
    case noUsableRuntimeDirectory
    case socketPathTooLong
  }

  struct Publication: Equatable {
    let directoryURL: URL
    let socketPath: String
    let record: LocalControlDiscoveryRecord
  }

  static let socketName = "c.sock"
  static let sunPathCapacity = 104

  let discoveryRecordURL: URL
  private let candidates: [URL]
  private let currentUserID: Int
  private let fileManager: FileManager
  private let metadataProvider: (String) -> LocalControlEndpointFileMetadata?
  private let processIsAlive: (Int32) -> Bool
  private let createDirectoryHandler: (URL) throws -> Void

  init(
    candidates: [URL]? = nil,
    discoveryRecordURL: URL? = nil,
    currentUserID: Int = Int(getuid()),
    fileManager: FileManager = .default,
    metadata: ((String) -> LocalControlEndpointFileMetadata?)? = nil,
    processIsAlive: @escaping (Int32) -> Bool = { kill($0, 0) == 0 },
    createDirectory: ((URL) throws -> Void)? = nil
  ) {
    let defaultCandidates = Self.defaultCandidates(currentUserID: currentUserID)
    self.candidates = candidates ?? defaultCandidates
    let resolvedDiscoveryRecordURL =
      discoveryRecordURL
      ?? defaultCandidates[0].appendingPathComponent("endpoint.json")
    self.discoveryRecordURL = resolvedDiscoveryRecordURL
    self.currentUserID = currentUserID
    self.fileManager = fileManager
    self.metadataProvider =
      metadata
      ?? {
        Self.defaultMetadata(
          forPath: $0,
          fileManager: fileManager,
          discoveryRecordURL: resolvedDiscoveryRecordURL
        )
      }
    self.processIsAlive = processIsAlive
    self.createDirectoryHandler =
      createDirectory ?? { url in
        try LocalControlDiscoverySecurity.prepareDirectory(url, currentUserID: currentUserID)
      }
  }

  func preparePublication(
    appBootID: String,
    instanceID: String,
    bundleID: String,
    pid: Int32,
    capabilities: [String],
    actions: [String],
    startedAt: Date = Date()
  ) throws -> Publication {
    guard
      let publication = try preparePublications(
        appBootID: appBootID,
        instanceID: instanceID,
        bundleID: bundleID,
        pid: pid,
        capabilities: capabilities,
        actions: actions,
        startedAt: startedAt
      ).first
    else {
      throw StartupError.noUsableRuntimeDirectory
    }
    return publication
  }

  func preparePublications(
    appBootID: String,
    instanceID: String,
    bundleID: String,
    pid: Int32,
    capabilities: [String],
    actions: [String],
    startedAt: Date = Date()
  ) throws -> [Publication] {
    var publications: [Publication] = []
    for candidate in candidates {
      let socketPath = candidate.appendingPathComponent(Self.socketName).path
      guard Self.socketPathFitsDarwinLimit(socketPath) else {
        continue
      }

      do {
        let parent = candidate.deletingLastPathComponent()
        try prepareRuntimeRoot(parent)
        try createDirectoryHandler(candidate)
        guard LocalControlDiscoverySecurity.isTrustedDirectory(
          candidate, currentUserID: currentUserID)
        else { continue }
        try removeStaleSocketIfSafe(atPath: socketPath)
        let record = LocalControlDiscoveryRecord(
          protocolName: LocalControlProtocol.name,
          schemaVersion: LocalControlProtocol.schemaVersion,
          appBootID: appBootID,
          instanceID: instanceID,
          pid: pid,
          bundleID: bundleID,
          socketPath: socketPath,
          startedAt: startedAt,
          capabilities: capabilities,
          actions: actions
        )
        publications.append(
          Publication(directoryURL: candidate, socketPath: socketPath, record: record)
        )
      } catch {
        continue
      }
    }

    guard !publications.isEmpty else {
      throw StartupError.noUsableRuntimeDirectory
    }
    return publications
  }

  func publish(_ publication: Publication) throws {
    let parent = discoveryRecordURL.deletingLastPathComponent()
    do {
      try prepareRuntimeRoot(parent.deletingLastPathComponent())
      try LocalControlDiscoverySecurity.prepareDirectory(parent, currentUserID: currentUserID)
    } catch {
      NSLog("Skipping local control discovery publication: untrusted directory %@", parent.path)
      return
    }
    let temporaryURL = parent.appendingPathComponent(
      ".\(discoveryRecordURL.lastPathComponent).tmp-\(UUID().uuidString)")
    let data = try JSONEncoder.localControl.encode(publication.record)
    let descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { throw POSIXError(.EACCES) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer {
      try? handle.close()
      try? fileManager.removeItem(at: temporaryURL)
    }
    try handle.write(contentsOf: data)
    try handle.close()
    guard rename(temporaryURL.path, discoveryRecordURL.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  /// Rewrites the record with a new boot ID, unless another app has published its own since.
  func republish(_ publication: Publication, appBootID: String) -> Publication {
    let record = publication.record
    let updated = Publication(
      directoryURL: publication.directoryURL,
      socketPath: publication.socketPath,
      record: LocalControlDiscoveryRecord(
        protocolName: record.protocolName,
        schemaVersion: record.schemaVersion,
        appBootID: appBootID,
        instanceID: record.instanceID,
        pid: record.pid,
        bundleID: record.bundleID,
        socketPath: record.socketPath,
        startedAt: record.startedAt,
        capabilities: record.capabilities,
        actions: record.actions
      )
    )
    if let current = try? readDiscoveryRecord(), current.instanceID == record.instanceID {
      try? publish(updated)
    }
    return updated
  }

  func readDiscoveryRecord() throws -> LocalControlDiscoveryRecord? {
    guard LocalControlDiscoverySecurity.isTrustedRecord(
      discoveryRecordURL, currentUserID: currentUserID) else {
      return nil
    }
    return try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: Data(contentsOf: discoveryRecordURL)
    )
  }

  func cleanUp(_ publication: Publication) {
    if let record = try? readDiscoveryRecord(),
      record.pid == getpid(),
      record.instanceID == publication.record.instanceID,
      record.socketPath == publication.record.socketPath
    {
      try? fileManager.removeItem(at: discoveryRecordURL)
    }
  }

  @discardableResult
  func removeStaleSocketIfSafe(atPath path: String) throws -> Bool {
    guard let metadata = metadataProvider(path),
      metadata.kind == .socket,
      metadata.ownerUserID == currentUserID
    else {
      return false
    }

    guard let processID = metadata.processID else {
      return false
    }

    if processIsAlive(processID) {
      return false
    }

    try fileManager.removeItem(atPath: path)
    return true
  }

  static func socketPathFitsDarwinLimit(_ path: String) -> Bool {
    let address = sockaddr_un()
    return path.utf8.count < MemoryLayout.size(ofValue: address.sun_path)
  }

  /// Each app flavour has its own socket directory, so its shells keep a valid
  /// `IBUDO_SOCKET_PATH` across relaunches whichever flavours are running.
  private static func defaultCandidates(currentUserID: Int = Int(getuid())) -> [URL] {
    let namespace = AppStorageNamespace.resolve(from: Bundle.main.infoDictionary)
    return [
      URL(fileURLWithPath: "/tmp/ibudo-\(currentUserID)", isDirectory: true),
      FileManager.default.temporaryDirectory
        .appendingPathComponent("ibudo-\(currentUserID)", isDirectory: true),
    ].map { $0.appendingPathComponent(namespace, isDirectory: true) }
  }

  private func prepareRuntimeRoot(_ root: URL) throws {
    if root.lastPathComponent == "ibudo-\(currentUserID)" {
      try LocalControlDiscoverySecurity.prepareDirectory(root, currentUserID: currentUserID)
    }
  }

  private static func defaultMetadata(
    forPath path: String,
    fileManager: FileManager,
    discoveryRecordURL: URL
  ) -> LocalControlEndpointFileMetadata? {
    var statBuffer = stat()
    guard lstat(path, &statBuffer) == 0 else {
      return nil
    }

    let kind: LocalControlEndpointFileMetadata.Kind
    switch statBuffer.st_mode & S_IFMT {
    case S_IFSOCK:
      kind = .socket
    case S_IFREG:
      kind = .regular
    default:
      kind = .other
    }

    let modificationDate =
      (try? fileManager.attributesOfItem(atPath: path)[.modificationDate] as? Date)
      ?? Date(timeIntervalSince1970: TimeInterval(statBuffer.st_mtimespec.tv_sec))
    let processID = defaultDiscoveryRecordProcessID(
      socketPath: path,
      discoveryRecordURL: discoveryRecordURL
    )
    return LocalControlEndpointFileMetadata(
      ownerUserID: Int(statBuffer.st_uid),
      kind: kind,
      modificationDate: modificationDate,
      processID: processID
    )
  }

  private static func defaultDiscoveryRecordProcessID(
    socketPath: String,
    discoveryRecordURL: URL
  ) -> Int32? {
    guard LocalControlDiscoverySecurity.isTrustedRecord(
      discoveryRecordURL, currentUserID: Int(getuid())),
      let data = try? Data(contentsOf: discoveryRecordURL),
      let record = try? JSONDecoder.localControl.decode(
        LocalControlDiscoveryRecord.self, from: data),
      record.protocolName == LocalControlProtocol.name,
      record.schemaVersion == LocalControlProtocol.schemaVersion,
      record.socketPath == socketPath
    else {
      return nil
    }
    return record.pid
  }
}
