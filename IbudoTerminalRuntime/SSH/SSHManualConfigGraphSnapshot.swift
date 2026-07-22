import Darwin
import Foundation
import IbudoCore

public enum SSHManualConfigGraphError: Error, Sendable, Equatable {
  case unsupportedMatchExec
  case unsupportedDynamicInclude
  case unsupportedDynamicMatch
  case unreadableSource
  case nonRegularSource
  case changingSource
  case sourceLimitExceeded
  case graphLimitExceeded
  case cycle
  case invalidSource
  case invalidSnapshotDirectory
  case manualConfigDrift
  case snapshotUnavailable
}

public final class SSHManualConfigGraphSnapshot: @unchecked Sendable {
  public static let maximumSourceFiles = 64
  public static let maximumIncludeDepth = 16
  public static let maximumSourceBytes = 256 * 1024
  public static let maximumTotalBytes = 2 * 1024 * 1024

  public let rootConfigURL: URL
  public let sourceURLs: [URL]
  public let sourceDigest: UInt64

  private let generationDirectoryURL: URL
  private let sourceToCapturedURL: [String: URL]
  private let sourceRecords: [SourceRecord]
  private let capturedEnvironment: [String: String]
  private let captureInput: CaptureInput
  private let lock = NSLock()
  private var cleanupRequested = false
  private var cleanupRemovalInProgress = false
  private var cleanupRemoved = false
  private var activeLeaseCount = 0

  fileprivate init(
    rootConfigURL: URL,
    generationDirectoryURL: URL,
    sourceToCapturedURL: [String: URL],
    sourceRecords: [SourceRecord],
    capturedEnvironment: [String: String],
    captureInput: CaptureInput,
    sourceDigest: UInt64
  ) {
    self.rootConfigURL = rootConfigURL
    self.generationDirectoryURL = generationDirectoryURL
    self.sourceToCapturedURL = sourceToCapturedURL
    self.sourceRecords = sourceRecords
    self.sourceURLs = sourceRecords.map(\.url)
    self.capturedEnvironment = capturedEnvironment
    self.captureInput = captureInput
    self.sourceDigest = sourceDigest
  }

  deinit { try? cleanup() }

  public static func capture(
    userConfigURL: URL?,
    systemConfigURL: URL?,
    environment: [String: String],
    hostIntent: SSHHostIntent,
    temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory,
    localShortHostName: String = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(
      String.init) ?? "localhost",
    localFullyQualifiedHostName: String = ProcessInfo.processInfo.hostName,
    localUserID: uid_t = getuid(),
    userSSHConfigDirectoryURL: URL? = nil,
    systemSSHConfigDirectoryURL: URL? = nil
  ) throws -> SSHManualConfigGraphSnapshot {
    let input = CaptureInput(
      userConfigURL: userConfigURL,
      systemConfigURL: systemConfigURL,
      environment: environment,
      originalHost: hostIntent.rawHost,
      temporaryDirectoryURL: temporaryDirectoryURL,
      localShortHostName: localShortHostName,
      localFullyQualifiedHostName: localFullyQualifiedHostName,
      localUserID: localUserID,
      userSSHConfigDirectoryURL: userSSHConfigDirectoryURL,
      systemSSHConfigDirectoryURL: systemSSHConfigDirectoryURL,
      sourceReadObserver: nil,
      accountHomeDirectories: [:],
      creationObserver: nil,
      validationObserver: nil,
      removalHandler: nil
    )
    var capture = try GraphCapture(input: input, writesSnapshot: true)
    return try capture.makeSnapshot()
  }

  static func captureForTesting(
    userConfigURL: URL,
    environment: [String: String],
    hostIntent: SSHHostIntent,
    temporaryDirectoryURL: URL,
    sourceReadObserver: @escaping @Sendable (URL) -> Void,
    accountHomeDirectories: [String: URL] = [:],
    creationObserver: (@Sendable (URL) -> Void)? = nil,
    validationObserver: (@Sendable () throws -> Void)? = nil,
    removalHandler: (@Sendable (URL) throws -> Void)? = nil
  ) throws -> SSHManualConfigGraphSnapshot {
    let input = CaptureInput(
      userConfigURL: userConfigURL,
      systemConfigURL: nil,
      environment: environment,
      originalHost: hostIntent.rawHost,
      temporaryDirectoryURL: temporaryDirectoryURL,
      localShortHostName: ProcessInfo.processInfo.hostName.split(separator: ".").first.map(
        String.init) ?? "localhost",
      localFullyQualifiedHostName: ProcessInfo.processInfo.hostName,
      localUserID: getuid(),
      userSSHConfigDirectoryURL: nil,
      systemSSHConfigDirectoryURL: nil,
      sourceReadObserver: sourceReadObserver,
      accountHomeDirectories: accountHomeDirectories,
      creationObserver: creationObserver,
      validationObserver: validationObserver,
      removalHandler: removalHandler
    )
    var capture = try GraphCapture(input: input, writesSnapshot: true)
    return try capture.makeSnapshot()
  }

  public func capturedURL(for sourceURL: URL) throws -> URL {
    let key = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
    guard let url = sourceToCapturedURL[key] else {
      throw SSHManualConfigGraphError.unreadableSource
    }
    return url
  }

  public func validateSourcesUnchanged(environment: [String: String]) throws {
    try captureInput.validationObserver?()
    guard environment == capturedEnvironment else {
      throw SSHManualConfigGraphError.manualConfigDrift
    }
    var input = captureInput
    input.environment = environment
    do {
      var capture = try GraphCapture(input: input, writesSnapshot: false)
      let current = try capture.scan()
      guard current.records == sourceRecords, current.digest == sourceDigest else {
        throw SSHManualConfigGraphError.manualConfigDrift
      }
    } catch let error as SSHManualConfigGraphError {
      if error == .manualConfigDrift { throw error }
      throw SSHManualConfigGraphError.manualConfigDrift
    } catch {
      throw SSHManualConfigGraphError.manualConfigDrift
    }
  }

  public func acquireLease() throws -> SSHManualConfigGraphLease {
    lock.lock()
    guard !cleanupRequested else {
      lock.unlock()
      throw SSHManualConfigGraphError.snapshotUnavailable
    }
    activeLeaseCount += 1
    lock.unlock()
    return SSHManualConfigGraphLease(snapshot: self)
  }

  public func cleanup() throws {
    lock.lock()
    cleanupRequested = true
    lock.unlock()
    try removeGenerationDirectoryIfEligible()
  }

  fileprivate func releaseLease() {
    lock.lock()
    activeLeaseCount -= 1
    lock.unlock()
    try? removeGenerationDirectoryIfEligible()
  }

  private func removeGenerationDirectoryIfEligible() throws {
    lock.lock()
    guard cleanupRequested, activeLeaseCount == 0, !cleanupRemoved,
      !cleanupRemovalInProgress
    else {
      lock.unlock()
      return
    }
    cleanupRemovalInProgress = true
    lock.unlock()
    do {
      if let removalHandler = captureInput.removalHandler {
        try removalHandler(generationDirectoryURL)
      } else if FileManager.default.fileExists(atPath: generationDirectoryURL.path) {
        try FileManager.default.removeItem(at: generationDirectoryURL)
      }
      lock.withLock {
        cleanupRemovalInProgress = false
        cleanupRemoved = true
      }
    } catch {
      lock.withLock { cleanupRemovalInProgress = false }
      throw error
    }
  }
}

public final class SSHManualConfigGraphLease: @unchecked Sendable {
  public let rootConfigURL: URL
  private let lock = NSLock()
  private var snapshot: SSHManualConfigGraphSnapshot?

  fileprivate init(snapshot: SSHManualConfigGraphSnapshot) {
    self.snapshot = snapshot
    rootConfigURL = snapshot.rootConfigURL
  }

  deinit { release() }

  public func release() {
    lock.lock()
    let snapshot = snapshot
    self.snapshot = nil
    lock.unlock()
    snapshot?.releaseLease()
  }
}

private struct CaptureInput {
  let userConfigURL: URL?
  let systemConfigURL: URL?
  var environment: [String: String]
  let originalHost: String
  let temporaryDirectoryURL: URL
  let localShortHostName: String
  let localFullyQualifiedHostName: String
  let localUserID: uid_t
  let userSSHConfigDirectoryURL: URL?
  let systemSSHConfigDirectoryURL: URL?
  let sourceReadObserver: (@Sendable (URL) -> Void)?
  let accountHomeDirectories: [String: URL]
  let creationObserver: (@Sendable (URL) -> Void)?
  let validationObserver: (@Sendable () throws -> Void)?
  let removalHandler: (@Sendable (URL) throws -> Void)?
}

private struct SourceRecord: Sendable, Equatable {
  let url: URL
  let origin: SourceOrigin
  let device: UInt64
  let inode: UInt64
  let bytes: Data
  let includePaths: [String]
}

private enum SourceOrigin: String, Sendable, Equatable {
  case user
  case system
}

private struct ScanResult {
  let records: [SourceRecord]
  let digest: UInt64
}

private struct GraphCapture {
  let input: CaptureInput
  let writesSnapshot: Bool
  private var generationDirectoryURL: URL?
  private var sourceToCapturedURL: [String: URL] = [:]
  private var records: [SourceRecord] = []
  private var activeIdentities: Set<String> = []
  private var capturedRoots: [(url: URL, origin: SourceOrigin)] = []
  private var totalBytes = 0
  private var unmatchedOrdinal = 0

  init(input: CaptureInput, writesSnapshot: Bool) throws {
    self.input = input
    self.writesSnapshot = writesSnapshot
    if writesSnapshot {
      let directory = input.temporaryDirectoryURL.appendingPathComponent(UUID().uuidString)
      guard mkdir(directory.path, 0o700) == 0 else {
        throw SSHManualConfigGraphError.invalidSnapshotDirectory
      }
      input.creationObserver?(directory)
      var info = stat()
      guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
        info.st_mode & 0o777 == 0o700,
        info.st_mode & S_IFMT == S_IFDIR
      else {
        try? FileManager.default.removeItem(at: directory)
        throw SSHManualConfigGraphError.invalidSnapshotDirectory
      }
      generationDirectoryURL = directory
    }
  }

  mutating func makeSnapshot() throws -> SSHManualConfigGraphSnapshot {
    guard let directory = generationDirectoryURL else {
      throw SSHManualConfigGraphError.invalidSnapshotDirectory
    }
    do {
      let result = try scan()
      let rootURL = directory.appendingPathComponent("config")
      let rootIncludes =
        capturedRoots
        .map {
          let boundary = $0.origin == .system ? "Host *\n" : ""
          return "\(boundary)Include \(quoted($0.url.path))\n"
        }.joined()
      try writeSnapshot(Data(rootIncludes.utf8), to: rootURL)
      return SSHManualConfigGraphSnapshot(
        rootConfigURL: rootURL,
        generationDirectoryURL: directory,
        sourceToCapturedURL: sourceToCapturedURL,
        sourceRecords: result.records,
        capturedEnvironment: input.environment,
        captureInput: input,
        sourceDigest: result.digest
      )
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  mutating func scan() throws -> ScanResult {
    for (root, origin) in [
      (input.userConfigURL, SourceOrigin.user),
      (input.systemConfigURL, SourceOrigin.system),
    ] {
      guard let root else { continue }
      var rootInfo = stat()
      if lstat(root.path, &rootInfo) == 0 {
        if let captured = try captureSource(root, depth: 1, origin: origin) {
          capturedRoots.append((captured, origin))
        }
      } else if errno != ENOENT {
        throw SSHManualConfigGraphError.unreadableSource
      }
    }
    return ScanResult(records: records, digest: digest(records))
  }

  private mutating func captureSource(
    _ requestedURL: URL,
    depth: Int,
    origin: SourceOrigin
  ) throws -> URL? {
    guard depth <= SSHManualConfigGraphSnapshot.maximumIncludeDepth else {
      throw SSHManualConfigGraphError.graphLimitExceeded
    }
    let sourceURL = requestedURL.resolvingSymlinksInPath().standardizedFileURL
    let read = try secureRead(sourceURL)
    let identity = "\(read.device):\(read.inode)"
    guard !activeIdentities.contains(identity) else { throw SSHManualConfigGraphError.cycle }
    let captureKey = "\(origin.rawValue):\(identity)"
    if let existing = sourceToCapturedURL[captureKey] { return existing }
    guard records.count < SSHManualConfigGraphSnapshot.maximumSourceFiles else {
      throw SSHManualConfigGraphError.graphLimitExceeded
    }
    totalBytes += read.bytes.count
    guard totalBytes <= SSHManualConfigGraphSnapshot.maximumTotalBytes else {
      throw SSHManualConfigGraphError.graphLimitExceeded
    }
    activeIdentities.insert(identity)
    defer { activeIdentities.remove(identity) }

    let parsed = try scanLines(read.bytes)
    var rewritten = read.bytes
    var resolvedIncludePaths: [String] = []
    var replacements: [(range: Range<Int>, value: String)] = []
    for include in parsed.includes {
      for token in include.tokens {
        let matches = try resolveInclude(token.value, origin: origin)
        if matches.isEmpty {
          unmatchedOrdinal += 1
          let unmatched =
            generationDirectoryURL?.appendingPathComponent("unmatched-\(unmatchedOrdinal)").path
            ?? "unmatched-\(unmatchedOrdinal)"
          replacements.append((token.range, quoted(unmatched)))
          resolvedIncludePaths.append("unmatched:\(token.value)")
        } else {
          var capturedPaths: [String] = []
          for match in matches {
            resolvedIncludePaths.append(match.resolvingSymlinksInPath().standardizedFileURL.path)
            if let captured = try captureSource(match, depth: depth + 1, origin: origin) {
              capturedPaths.append(quoted(captured.path))
            }
          }
          replacements.append((token.range, capturedPaths.joined(separator: " ")))
        }
      }
    }
    for replacement in replacements.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
      rewritten.replaceSubrange(replacement.range, with: Data(replacement.value.utf8))
    }
    guard records.count < SSHManualConfigGraphSnapshot.maximumSourceFiles else {
      throw SSHManualConfigGraphError.graphLimitExceeded
    }
    let capturedURL =
      generationDirectoryURL?.appendingPathComponent("source-\(records.count).conf")
      ?? URL(fileURLWithPath: "/scan/source-\(records.count).conf")
    if writesSnapshot { try writeSnapshot(rewritten, to: capturedURL) }
    sourceToCapturedURL[captureKey] = capturedURL
    sourceToCapturedURL[sourceURL.path] = capturedURL
    records.append(
      SourceRecord(
        url: sourceURL,
        origin: origin,
        device: read.device,
        inode: read.inode,
        bytes: read.bytes,
        includePaths: resolvedIncludePaths
      ))
    return capturedURL
  }

  private func secureRead(_ url: URL) throws -> (bytes: Data, device: UInt64, inode: UInt64) {
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { throw SSHManualConfigGraphError.unreadableSource }
    defer { close(descriptor) }
    var before = stat()
    guard fstat(descriptor, &before) == 0 else { throw SSHManualConfigGraphError.unreadableSource }
    guard before.st_mode & S_IFMT == S_IFREG else {
      throw SSHManualConfigGraphError.nonRegularSource
    }
    guard before.st_size <= SSHManualConfigGraphSnapshot.maximumSourceBytes else {
      throw SSHManualConfigGraphError.sourceLimitExceeded
    }
    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw SSHManualConfigGraphError.unreadableSource
      }
      bytes.append(buffer, count: count)
      guard bytes.count <= SSHManualConfigGraphSnapshot.maximumSourceBytes else {
        throw SSHManualConfigGraphError.sourceLimitExceeded
      }
    }
    var after = stat()
    input.sourceReadObserver?(url)
    guard fstat(descriptor, &after) == 0 else { throw SSHManualConfigGraphError.unreadableSource }
    var pathAfter = stat()
    guard stat(url.path, &pathAfter) == 0 else {
      throw SSHManualConfigGraphError.changingSource
    }
    guard before.st_dev == after.st_dev, before.st_ino == after.st_ino,
      before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
      before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
      before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
      before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
      before.st_dev == pathAfter.st_dev, before.st_ino == pathAfter.st_ino,
      before.st_ctimespec.tv_sec == pathAfter.st_ctimespec.tv_sec,
      before.st_ctimespec.tv_nsec == pathAfter.st_ctimespec.tv_nsec
    else { throw SSHManualConfigGraphError.changingSource }
    guard !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil else {
      throw SSHManualConfigGraphError.invalidSource
    }
    return (bytes, UInt64(before.st_dev), UInt64(before.st_ino))
  }

  private func scanLines(_ bytes: Data) throws -> ParsedSource {
    let rawBytes = Array(bytes)
    var includes: [IncludeDirective] = []
    var lineStart = 0
    for lineEnd in 0...rawBytes.count
    where lineEnd == rawBytes.count || rawBytes[lineEnd] == 10 {
      let lineString = String(decoding: rawBytes[lineStart..<lineEnd], as: UTF8.self)
      let tokens = lexicalTokens(lineString)
      if let matchTokens = directiveValueTokens(tokens, named: "match") {
        try validateMatchCriteria(matchTokens)
      }
      if let valueTokens = directiveValueTokens(tokens, named: "include"), !valueTokens.isEmpty {
        includes.append(
          IncludeDirective(
            tokens: valueTokens.map {
              LexicalToken(
                value: $0.value,
                range: (lineStart + $0.range.lowerBound)..<(lineStart + $0.range.upperBound)
              )
            }))
      }
      lineStart = lineEnd + 1
    }
    return ParsedSource(includes: includes)
  }

  private func directiveValueTokens(
    _ tokens: [LexicalToken], named directive: String
  ) -> [LexicalToken]? {
    guard let first = tokens.first else { return nil }
    let pieces = first.value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard pieces[0].lowercased() == directive else { return nil }
    if pieces.count == 2, !pieces[1].isEmpty {
      let offset = first.range.lowerBound + pieces[0].utf8.count + 1
      return [LexicalToken(value: String(pieces[1]), range: offset..<first.range.upperBound)]
        + tokens.dropFirst()
    }
    var values = Array(tokens.dropFirst())
    guard let value = values.first?.value else { return values }
    if value == "=" { return Array(values.dropFirst()) }
    if value.hasPrefix("=") {
      if value.count == 1 { return Array(values.dropFirst()) }
      let firstValue = values.removeFirst()
      values.insert(
        LexicalToken(
          value: String(value.dropFirst()),
          range: (firstValue.range.lowerBound + 1)..<firstValue.range.upperBound
        ),
        at: 0
      )
    }
    return values
  }

  private func validateMatchCriteria(_ tokens: [LexicalToken]) throws {
    let stableWithArgument = Set(["host", "originalhost", "user", "localuser", "tagged"])
    var index = 0
    while index < tokens.count {
      let raw = tokens[index].value.lowercased()
      let unnegated = raw.hasPrefix("!") ? String(raw.dropFirst()) : raw
      let pieces = unnegated.split(
        separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let criterion = String(pieces[0])
      if criterion == "exec" { throw SSHManualConfigGraphError.unsupportedMatchExec }
      if criterion == "localnetwork" || criterion == "canonical" || criterion == "command" {
        throw SSHManualConfigGraphError.unsupportedDynamicMatch
      }
      if criterion == "all" || criterion == "final" {
        index += 1
      } else if stableWithArgument.contains(criterion) {
        index += pieces.count == 2 && !pieces[1].isEmpty ? 1 : 2
      } else {
        return
      }
    }
  }

  private func lexicalTokens(_ line: String) -> [LexicalToken] {
    let bytes = Array(line.utf8)
    var result: [LexicalToken] = []
    var index = 0
    while index < bytes.count {
      while index < bytes.count, bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 13 {
        index += 1
      }
      if index == bytes.count || bytes[index] == 35 { break }
      let start = index
      var value: [UInt8] = []
      var quote: UInt8?
      while index < bytes.count {
        let byte = bytes[index]
        if quote == nil, byte == 35 || byte == 32 || byte == 9 || byte == 13 { break }
        if byte == 39 || byte == 34 {
          if quote == byte {
            quote = nil
          } else if quote == nil {
            quote = byte
          } else {
            value.append(byte)
          }
        } else if byte == 92, index + 1 < bytes.count {
          index += 1
          value.append(bytes[index])
        } else {
          value.append(byte)
        }
        index += 1
      }
      result.append(
        LexicalToken(value: String(decoding: value, as: UTF8.self), range: start..<index))
    }
    return result
  }

  private func resolveInclude(_ value: String, origin: SourceOrigin) throws -> [URL] {
    let expanded = try expand(value, origin: origin)
    let configDirectory: URL
    switch origin {
    case .user:
      configDirectory =
        input.userSSHConfigDirectoryURL
        ?? URL(fileURLWithPath: input.environment["HOME"] ?? "").appendingPathComponent(".ssh")
    case .system:
      configDirectory = input.systemSSHConfigDirectoryURL ?? URL(fileURLWithPath: "/etc/ssh")
    }
    let absolute =
      expanded.hasPrefix("/")
      ? expanded : configDirectory.appendingPathComponent(expanded).path
    guard containsGlobMeta(absolute) else {
      var info = stat()
      return lstat(absolute, &info) == 0 ? [URL(fileURLWithPath: absolute)] : []
    }
    return try nativeGlob(absolute)
  }

  private func expand(_ source: String, origin: SourceOrigin) throws -> String {
    var value = try expandEnvironment(source)
    if origin == .user { value = try expandTilde(value) }
    guard !value.contains("${") else { throw SSHManualConfigGraphError.invalidSource }
    return try expandPercentTokens(value)
  }

  private func expandEnvironment(_ source: String) throws -> String {
    let bytes = Array(source.utf8)
    var result = ""
    var index = 0
    while index < bytes.count {
      guard bytes[index] == 36 else {
        let literalStart = index
        while index < bytes.count, bytes[index] != 36 { index += 1 }
        result += String(decoding: bytes[literalStart..<index], as: UTF8.self)
        continue
      }
      let start = index
      index += 1
      guard index < bytes.count, bytes[index] == 123 else {
        result.append("$")
        index = start + 1
        continue
      }
      index += 1
      let nameStart = index
      while index < bytes.count, bytes[index] != 125 { index += 1 }
      guard index < bytes.count else { throw SSHManualConfigGraphError.invalidSource }
      let name = String(decoding: bytes[nameStart..<index], as: UTF8.self)
      index += 1
      guard let replacement = input.environment[name] else {
        throw SSHManualConfigGraphError.invalidSource
      }
      result += replacement
    }
    return result
  }

  private func expandTilde(_ value: String) throws -> String {
    guard value.hasPrefix("~") else { return value }
    let slash = value.firstIndex(of: "/")
    let accountEnd = slash ?? value.endIndex
    let account = String(value[value.index(after: value.startIndex)..<accountEnd])
    let home: URL
    if account.isEmpty {
      guard let path = input.environment["HOME"] else {
        throw SSHManualConfigGraphError.invalidSource
      }
      home = URL(fileURLWithPath: path)
    } else if let injected = input.accountHomeDirectories[account] {
      home = injected
    } else {
      home = try localAccountHome(account)
    }
    guard let slash else { return home.path }
    return home.appendingPathComponent(String(value[value.index(after: slash)...])).path
  }

  private func localAccountHome(_ account: String) throws -> URL {
    guard !account.isEmpty, account.utf8.count <= 256 else {
      throw SSHManualConfigGraphError.invalidSource
    }
    var entry = passwd()
    var result: UnsafeMutablePointer<passwd>?
    var buffer = [CChar](repeating: 0, count: 16 * 1024)
    let status = getpwnam_r(account, &entry, &buffer, buffer.count, &result)
    guard status == 0, result != nil, let directory = entry.pw_dir else {
      throw SSHManualConfigGraphError.invalidSource
    }
    return URL(fileURLWithPath: String(cString: directory))
  }

  private func expandPercentTokens(_ value: String) throws -> String {
    var result = ""
    var index = value.startIndex
    while index < value.endIndex {
      guard value[index] == "%" else {
        result.append(value[index])
        index = value.index(after: index)
        continue
      }
      let tokenIndex = value.index(after: index)
      guard tokenIndex < value.endIndex else {
        throw SSHManualConfigGraphError.invalidSource
      }
      let replacement: String
      switch value[tokenIndex] {
      case "%": replacement = "%"
      case "d": replacement = input.environment["HOME"] ?? ""
      case "i": replacement = String(input.localUserID)
      case "L": replacement = input.localShortHostName
      case "l": replacement = input.localFullyQualifiedHostName
      case "n": replacement = input.originalHost
      case "u": replacement = input.environment["USER"] ?? input.environment["LOGNAME"] ?? ""
      case "C", "h", "j", "k", "p", "r":
        throw SSHManualConfigGraphError.unsupportedDynamicInclude
      default:
        throw SSHManualConfigGraphError.invalidSource
      }
      result += replacement
      index = value.index(after: tokenIndex)
    }
    return result
  }

  private func containsGlobMeta(_ path: String) -> Bool {
    path.contains("*") || path.contains("?") || path.contains("[")
  }

  private func nativeGlob(_ path: String) throws -> [URL] {
    var result = glob_t()
    defer { globfree(&result) }
    let status = Darwin.glob(path, GLOB_NOSORT, nil, &result)
    if status == GLOB_NOMATCH { return [] }
    guard status == 0 else { throw SSHManualConfigGraphError.unreadableSource }
    return (0..<Int(result.gl_matchc)).compactMap { index in
      result.gl_pathv[index].map { URL(fileURLWithPath: String(cString: $0)) }
    }.sorted { $0.path < $1.path }
  }

  private func writeSnapshot(_ data: Data, to url: URL) throws {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
      throw SSHManualConfigGraphError.invalidSnapshotDirectory
    }
    var succeeded = false
    defer {
      close(descriptor)
      if !succeeded { unlink(url.path) }
    }
    input.creationObserver?(url)
    let wroteAll = data.withUnsafeBytes { buffer -> Bool in
      guard var pointer = buffer.baseAddress else { return true }
      var remaining = buffer.count
      while remaining > 0 {
        let count = Darwin.write(descriptor, pointer, remaining)
        if count > 0 {
          pointer = pointer.advanced(by: count)
          remaining -= count
        } else if count < 0, errno == EINTR {
          continue
        } else {
          return false
        }
      }
      return true
    }
    var info = stat()
    guard wroteAll, fsync(descriptor) == 0, fstat(descriptor, &info) == 0,
      info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & 0o777 == 0o600
    else {
      throw SSHManualConfigGraphError.invalidSnapshotDirectory
    }
    succeeded = true
  }

  private func sourceKey(_ url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
  }

  private func digest(_ records: [SourceRecord]) -> UInt64 {
    var value: UInt64 = 14_695_981_039_346_656_037
    for record in records {
      for byte in record.url.path.utf8 {
        value = (value ^ UInt64(byte)) &* 1_099_511_628_211
      }
      for byte in record.bytes {
        value = (value ^ UInt64(byte)) &* 1_099_511_628_211
      }
      for byte in record.includePaths.joined(separator: "\0").utf8 {
        value = (value ^ UInt64(byte)) &* 1_099_511_628_211
      }
    }
    return value
  }

  private func quoted(_ path: String) -> String {
    "\"\(path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
  }
}

private struct ParsedSource {
  let includes: [IncludeDirective]
}

private struct IncludeDirective {
  let tokens: [LexicalToken]
}

private struct LexicalToken {
  let value: String
  let range: Range<Int>
}
