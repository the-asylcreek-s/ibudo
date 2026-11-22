import Foundation
import IbudoCore

public struct OpenSSHConfigImporter: Sendable {
  public static let importerVersion: UInt = 1
  private let beforeRootRead: @Sendable (URL) -> Void
  private let onPhysicalRead: @Sendable (URL) -> Void
  private let onHandleClose: @Sendable (URL) -> Void
  private let usesByteCache: Bool

  public init() {
    beforeRootRead = { _ in }
    onPhysicalRead = { _ in }
    onHandleClose = { _ in }
    usesByteCache = true
  }

  init(beforeRootRead: @escaping @Sendable (URL) -> Void) {
    self.beforeRootRead = beforeRootRead
    self.onPhysicalRead = { _ in }
    self.onHandleClose = { _ in }
    self.usesByteCache = true
  }

  init(onPhysicalRead: @escaping @Sendable (URL) -> Void) {
    self.beforeRootRead = { _ in }
    self.onPhysicalRead = onPhysicalRead
    self.onHandleClose = { _ in }
    self.usesByteCache = true
  }

  init(
    usesByteCache: Bool,
    onPhysicalRead: @escaping @Sendable (URL) -> Void
  ) {
    self.beforeRootRead = { _ in }
    self.onPhysicalRead = onPhysicalRead
    self.onHandleClose = { _ in }
    self.usesByteCache = usesByteCache
  }

  init(
    onPhysicalRead: @escaping @Sendable (URL) -> Void,
    onHandleClose: @escaping @Sendable (URL) -> Void
  ) {
    self.beforeRootRead = { _ in }
    self.onPhysicalRead = onPhysicalRead
    self.onHandleClose = onHandleClose
    self.usesByteCache = true
  }

  public func preview(rootURL: URL) async -> SSHImportPreview {
    let work = Task.detached(priority: nil) {
      do {
        try Task.checkCancellation()
        var evaluator = Evaluator(
          beforeRootRead: beforeRootRead,
          onPhysicalRead: onPhysicalRead,
          onHandleClose: onHandleClose,
          usesByteCache: usesByteCache
        )
        return try evaluator.evaluate(rootURL: rootURL)
      } catch is CancellationError {
        return try! SSHImportPreview()
      } catch let failure as RootError {
        return try! SSHImportPreview(rootFailure: failure.failure)
      } catch {
        return try! SSHImportPreview(rootFailure: .invalidRoot)
      }
    }
    return await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
  }
}

private enum RootError: Error {
  case failure(SSHImportRootFailure)

  var failure: SSHImportRootFailure {
    switch self { case .failure(let failure): failure }
  }
}

private struct ParsedLine {
  let keyword: String
  let values: [String]
  let remainder: String
  let span: SSHSourceSpan
}

private struct HostBlock {
  let declaration: ParsedLine
  var endLine: UInt
  var directives: [ParsedLine] = []
  var reasons: [SSHImportReasonCode] = []
}

private struct Evaluator {
  let beforeRootRead: @Sendable (URL) -> Void
  let onPhysicalRead: @Sendable (URL) -> Void
  let onHandleClose: @Sendable (URL) -> Void
  let usesByteCache: Bool
  private var cache: [String: String] = [:]
  private var active: Set<String> = []
  private var distinct: Set<String> = []
  private var occurrences = 0
  private var evaluatedBytes = 0
  private var outcomes: [SSHImportOutcome] = []
  private var profileOrdinal: UInt64 = 0
  private var globTraversalVisits = 0
  private var globTraversalExceeded = false
  private var hasGlobalDependency = false
  private var hasUnsupportedSelectorDependency = false

  init(
    beforeRootRead: @escaping @Sendable (URL) -> Void,
    onPhysicalRead: @escaping @Sendable (URL) -> Void,
    onHandleClose: @escaping @Sendable (URL) -> Void,
    usesByteCache: Bool
  ) {
    self.beforeRootRead = beforeRootRead
    self.onPhysicalRead = onPhysicalRead
    self.onHandleClose = onHandleClose
    self.usesByteCache = usesByteCache
  }

  mutating func evaluate(rootURL: URL) throws -> SSHImportPreview {
    let root = rootURL.standardizedFileURL
    guard FileManager.default.fileExists(atPath: root.path) else { return try SSHImportPreview() }
    beforeRootRead(root)
    do {
      try evaluateFile(root, depth: 1, currentBlock: nil, isRoot: true)
      return try SSHImportPreview(outcomes: outcomes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as RootError {
      if !FileManager.default.fileExists(atPath: root.path) { return try SSHImportPreview() }
      throw error
    } catch {
      throw RootError.failure(.invalidRoot)
    }
  }

  private mutating func evaluateFile(
    _ url: URL, depth: Int, currentBlock: HostBlock?, isRoot: Bool
  ) throws {
    try Task.checkCancellation()
    guard depth <= SSHImportLimits.maxIncludeDepth,
      occurrences < SSHImportLimits.maxOccurrences
    else { try failOccurrence(currentBlock, at: url, root: isRoot, reason: .resourceLimitExceeded); return }
    occurrences += 1
    let identity = resourceIdentity(for: url)
    guard !active.contains(identity) else {
      try failOccurrence(currentBlock, at: url, root: isRoot, reason: .includeUnavailable); return
    }
    if distinct.insert(identity).inserted, distinct.count > SSHImportLimits.maxDistinctFiles {
      try failOccurrence(currentBlock, at: url, root: isRoot, reason: .resourceLimitExceeded); return
    }
    let text: String
    do { text = try read(url, identity: identity) } catch {
      if error is CancellationError { throw CancellationError() }
      if isRoot {
        if error is LimitError { throw RootError.failure(.resourceLimitExceeded) }
        throw (error as? RootError) ?? RootError.failure(.unreadableRoot)
      }
      try reject(block: currentBlock, fallbackURL: url, reason: error is LimitError ? .resourceLimitExceeded : .includeUnavailable)
      return
    }
    evaluatedBytes += text.utf8.count
    guard evaluatedBytes <= SSHImportLimits.maxEvaluatedBytes else {
      try failOccurrence(currentBlock, at: url, root: isRoot, reason: .resourceLimitExceeded); return
    }
    active.insert(identity)
    defer { active.remove(identity) }
    try parse(text, sourceURL: url, depth: depth, inheritedBlock: currentBlock)
  }

  private mutating func parse(
    _ text: String, sourceURL: URL, depth: Int, inheritedBlock: HostBlock?
  ) throws {
    var block = inheritedBlock
    var isInsideMatch = false
    var isInsideRejectedHost = false
    var rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
    if text.hasSuffix("\n"), rawLines.last?.isEmpty == true { rawLines.removeLast() }
    for (offset, raw) in rawLines.enumerated() {
      try Task.checkCancellation()
      let lineNumber = UInt(offset + 1)
      guard let line = try tokenize(String(raw), source: sourceURL.path, line: lineNumber) else {
        if block?.declaration.span.sourceID == sourceURL.path { block?.endLine = lineNumber }
        continue
      }
      switch line.keyword {
      case "host":
        if var existing = block, inheritedBlock == nil {
          existing.endLine = lineNumber - 1
          try finish(existing)
        }
        block = HostBlock(
          declaration: line,
          endLine: lineNumber,
          reasons: hasGlobalDependency || hasUnsupportedSelectorDependency
            ? [.unsupportedOption] : []
        )
        isInsideMatch = false
        isInsideRejectedHost = false
      case "__invalid_host__":
        if var existing = block, inheritedBlock == nil {
          existing.endLine = max(existing.declaration.span.startLine, lineNumber - 1)
          try finish(existing)
        }
        try appendRejection(line.span, [.unsupportedOption])
        block = nil
        isInsideMatch = false
        isInsideRejectedHost = true
      case "match":
        if var existing = block {
          existing.endLine = max(existing.declaration.span.startLine, lineNumber - 1)
          if inheritedBlock == nil { try finish(existing) } else { try reject(block: existing, fallbackURL: sourceURL, reason: .unsupportedOption) }
        }
        block = nil
        isInsideMatch = true
        isInsideRejectedHost = false
      case "include":
        if isInsideRejectedHost { continue }
        if isInsideMatch {
          try appendRejection(line.span, [.unsupportedOption])
          continue
        }
        if block?.declaration.span.sourceID == sourceURL.path { block?.endLine = lineNumber }
        if line.values.isEmpty {
          if block != nil { block?.reasons.append(.includeUnavailable) } else { try appendRejection(line.span, [.includeUnavailable]) }
          continue
        }
        if var existing = block {
          existing.directives.append(line)
          block = existing
        }
        for pattern in line.values {
          guard !hasExpansion(pattern) else {
            if block != nil { block?.reasons.append(.includeUnavailable) } else { try appendRejection(line.span, [.includeUnavailable]) }
            continue
          }
          let urls = resolve(pattern, relativeTo: sourceURL.deletingLastPathComponent())
          if globTraversalExceeded {
            if block != nil { block?.reasons.append(.resourceLimitExceeded) } else { try appendRejection(line.span, [.resourceLimitExceeded]) }
            continue
          }
          guard !urls.isEmpty else {
            if block != nil { block?.reasons.append(.includeUnavailable) } else { try appendRejection(line.span, [.includeUnavailable]) }
            continue
          }
          for include in urls {
            if var hostBlock = block {
              try mergeHostInclude(include, depth: depth + 1, into: &hostBlock)
              block = hostBlock
            } else {
              try evaluateFile(include, depth: depth + 1, currentBlock: nil, isRoot: false)
            }
          }
        }
      default:
        guard var existing = block else {
          if !isInsideMatch, !isInsideRejectedHost { hasGlobalDependency = true }
          continue
        }
        if existing.declaration.span.sourceID == sourceURL.path { existing.endLine = lineNumber }
        existing.directives.append(line)
        block = existing
      }
    }
    if inheritedBlock == nil, let block { try finish(block) } else if let inheritedBlock, let block, block.declaration.span == inheritedBlock.declaration.span {
      try finish(block)
    }
  }

  private mutating func mergeHostInclude(
    _ url: URL, depth: Int, into block: inout HostBlock
  ) throws {
    try Task.checkCancellation()
    guard depth <= SSHImportLimits.maxIncludeDepth,
      occurrences < SSHImportLimits.maxOccurrences
    else { block.reasons.append(.resourceLimitExceeded); return }
    occurrences += 1
    let path = url.standardizedFileURL.path
    let identity = resourceIdentity(for: url)
    guard !active.contains(identity) else { block.reasons.append(.includeUnavailable); return }
    if distinct.insert(identity).inserted, distinct.count > SSHImportLimits.maxDistinctFiles {
      block.reasons.append(.resourceLimitExceeded)
      return
    }
    let text: String
    do { text = try read(url, identity: identity) } catch {
      if error is CancellationError { throw CancellationError() }
      block.reasons.append(error is LimitError ? .resourceLimitExceeded : .includeUnavailable)
      return
    }
    evaluatedBytes += text.utf8.count
    guard evaluatedBytes <= SSHImportLimits.maxEvaluatedBytes else {
      block.reasons.append(.resourceLimitExceeded)
      return
    }
    active.insert(identity)
    defer { active.remove(identity) }
    for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      try Task.checkCancellation()
      guard let line = try tokenize(String(raw), source: path, line: UInt(offset + 1)) else { continue }
      if line.keyword == "host" || line.keyword == "match" {
        if line.keyword == "host", isUnsupportedSelector(line.values) {
          hasUnsupportedSelectorDependency = true
        }
        block.reasons.append(.unsupportedOption)
      } else if line.keyword == "include" {
        if line.values.isEmpty {
          block.reasons.append(.includeUnavailable)
          continue
        }
        for pattern in line.values {
          guard !hasExpansion(pattern) else { block.reasons.append(.includeUnavailable); continue }
          let matches = resolve(pattern, relativeTo: url.deletingLastPathComponent())
          if globTraversalExceeded {
            block.reasons.append(.resourceLimitExceeded)
            continue
          }
          guard !matches.isEmpty else { block.reasons.append(.includeUnavailable); continue }
          for match in matches { try mergeHostInclude(match, depth: depth + 1, into: &block) }
        }
      } else {
        block.directives.append(line)
      }
    }
  }

  private mutating func finish(_ block: HostBlock) throws {
    let selectors = block.declaration.values
    var reasons = block.reasons
    if selectors.isEmpty || selectors.first?.isEmpty == true {
      try appendRejection(try blockSpan(block), [.emptyHostSelector])
      return
    }
    guard !isUnsupportedSelector(selectors), let selector = selectors.first else {
      hasUnsupportedSelectorDependency = true
      try appendRejection(try blockSpan(block), [.unsupportedOption])
      return
    }
    var hostName: String?, user: String?, port: UInt16?
    var identities: [String] = [], setEnv: [SSHEnvironmentAssignment] = []
    var identitiesOnly: SSHYesNo?, addKeys: SSHAddKeysToAgentValue?
    var permit: SSHYesNo?, command: String?, proxyCommand: String?
    var connectTimeout: UInt32?, strictHostKeyChecking: SSHStrictHostKeyChecking?
    var userKnownHostsFile: String?, logLevel: SSHLogLevel?
    var seen: Set<String> = []
    var spans: [SSHSourceSpan] = []
    for line in block.directives where line.keyword != "include" {
      spans.append(line.span)
      let additive = line.keyword == "identityfile" || line.keyword == "setenv"
      if !additive, !seen.insert(line.keyword).inserted { reasons.append(.unsupportedOption); continue }
      switch line.keyword {
      case "hostname": hostName = literal(line.values, reason: .invalidAddress, into: &reasons)
      case "user": user = literal(line.values, reason: .invalidUser, into: &reasons)
      case "port":
        if line.values.count == 1, let value = UInt16(line.values[0]), value > 0 { port = value } else { reasons.append(.invalidPort) }
      case "identityfile":
        if line.values.count == 1, line.values[0].lowercased() != "none", !hasExpansion(line.values[0]) { identities.append(line.values[0]) } else { reasons.append(.invalidIdentityFile) }
      case "identitiesonly": identitiesOnly = yesNo(line.values, reasons: &reasons)
      case "addkeystoagent":
        if line.values.count == 1 { addKeys = SSHAddKeysToAgentValue(rawValue: line.values[0].lowercased()) }
        if addKeys == nil { reasons.append(.unsupportedOption) }
      case "setenv":
        for value in line.values {
          let pieces = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
          do {
            guard pieces.count == 2, !hasExpansion(value) else { throw NSError() }
            setEnv.append(try SSHEnvironmentAssignment(name: String(pieces[0]), value: String(pieces[1])))
          } catch { reasons.append(.invalidSetEnv) }
        }
      case "permitlocalcommand": permit = yesNo(line.values, reasons: &reasons)
      case "localcommand":
        if line.remainder.isEmpty || hasLocalCommandExpansion(line.remainder) { reasons.append(.localCommandExecution) } else { command = line.remainder }
      case "proxycommand":
        if line.remainder.isEmpty { reasons.append(.unsupportedOption) } else { proxyCommand = line.remainder }
      case "connecttimeout":
        if line.values.count == 1, let value = UInt32(line.values[0]), value <= SSHProfileLimits.maxConnectTimeout { connectTimeout = value } else { reasons.append(.unsupportedOption) }
      case "stricthostkeychecking":
        if line.values.count == 1 {
          let value = line.values[0].lowercased()
          switch value {
          case "true": strictHostKeyChecking = .yes
          case "false": strictHostKeyChecking = .no
          default: strictHostKeyChecking = SSHStrictHostKeyChecking(rawValue: value)
          }
        }
        if strictHostKeyChecking == nil { reasons.append(.unsupportedOption) }
      case "userknownhostsfile":
        userKnownHostsFile = literal(line.values, reason: .unsupportedOption, into: &reasons)
      case "loglevel":
        if line.values.count == 1 { logLevel = SSHLogLevel(rawValue: line.values[0].lowercased()) }
        if logLevel == nil { reasons.append(.unsupportedOption) }
      default: reasons.append(.unsupportedOption)
      }
    }
    if command != nil && permit != .yes { reasons.append(.localCommandExecution) }
    reasons = unique(reasons)
    if !reasons.isEmpty { try appendRejection(try blockSpan(block), reasons); return }
    do {
      let options = try SSHProfileOptions(identitiesOnly: identitiesOnly, addKeysToAgent: addKeys, setEnv: setEnv, permitLocalCommand: permit, localCommand: command, proxyCommand: proxyCommand, connectTimeout: connectTimeout, strictHostKeyChecking: strictHostKeyChecking, userKnownHostsFile: userKnownHostsFile, logLevel: logLevel)
      let declaration = try blockSpan(block)
      let provenance = try SSHProfileSourceProvenance(sourceID: declaration.sourceID, hostSelector: selector, declaration: declaration, contributingSpans: spans, importerVersion: OpenSSHConfigImporter.importerVersion)
      let input = try SSHImportCandidateInput(hostSelector: selector, hostName: hostName, user: user, port: port, identityFilePaths: identities, options: options, provenance: provenance)
      profileOrdinal += 1
      let profile = try input.makeProfile(id: stableID(provenance, ordinal: profileOrdinal), commitTimestamp: Date(timeIntervalSince1970: 0))
      var warningReasons: [SSHImportReasonCode] = []
      if command != nil { warningReasons.append(.localCommandExecution) }
      if proxyCommand != nil { warningReasons.append(.proxyCommandExecution) }
      if let warning = SSHImportReasonCode.hostKeyWarning(for: options) { warningReasons.append(warning) }
      outcomes.append(warningReasons.isEmpty
        ? .accepted(try SSHImportAcceptedCandidate(profile: profile))
        : .warned(try SSHImportWarnedCandidate(profile: profile, reasonCodes: warningReasons)))
    } catch { try appendRejection(try blockSpan(block), [.unsupportedOption]) }
  }

  private mutating func read(_ url: URL, identity: String) throws -> String {
    if usesByteCache, let cached = cache[identity] { return cached }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true else { throw RootError.failure(.invalidRoot) }
    guard (values.fileSize ?? SSHImportLimits.maxBytesPerFile + 1) <= SSHImportLimits.maxBytesPerFile else { throw LimitError() }
    let handle = try FileHandle(forReadingFrom: url)
    defer {
      try? handle.close()
      onHandleClose(url)
    }
    onPhysicalRead(url)
    var data = Data()
    while true {
      try Task.checkCancellation()
      let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
      if chunk.isEmpty { break }
      data.append(chunk)
      guard data.count <= SSHImportLimits.maxBytesPerFile else { throw LimitError() }
    }
    guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw RootError.failure(.invalidRoot) }
    if usesByteCache { cache[identity] = text }
    return text
  }

  private func tokenize(_ raw: String, source: String, line: UInt) throws -> ParsedLine? {
    var tokens: [String] = [], current = "", quoted: Character?, escaped = false
    var consumedSeparatedEquals = false
    for char in raw {
      if escaped { current.append(char); escaped = false; continue }
      if char == "\\" { escaped = true; continue }
      if let quote = quoted { if char == quote { quoted = nil } else { current.append(char) }; continue }
      if char == "\"" || char == "'" { quoted = char; continue }
      if char == "#" { break }
      if char == "=", current.isEmpty, tokens.count == 1,
         !consumedSeparatedEquals, !tokens[0].contains("=") {
        consumedSeparatedEquals = true
        continue
      }
      if char.isWhitespace { if !current.isEmpty { tokens.append(current); current = "" } } else { current.append(char) }
    }
    if quoted != nil {
      let malformedKeyword = tokens.first ?? current
      return ParsedLine(
        keyword: malformedKeyword.split(separator: "=", maxSplits: 1).first?.lowercased() == "host" ? "__invalid_host__" : "__invalid__",
        values: [],
        remainder: "",
        span: try SSHSourceSpan(sourceID: source, startLine: line, endLine: line)
      )
    }
    if escaped {
      let malformedKeyword = tokens.first ?? current
      return ParsedLine(
        keyword: malformedKeyword.split(separator: "=", maxSplits: 1).first?.lowercased() == "host" ? "__invalid_host__" : "__invalid__",
        values: [], remainder: "",
        span: try SSHSourceSpan(sourceID: source, startLine: line, endLine: line)
      )
    }
    if !current.isEmpty { tokens.append(current) }
    guard let firstToken = tokens.first else { return nil }
    let keyword: String
    let values: [String]
    if let equals = firstToken.firstIndex(of: "=") {
      keyword = String(firstToken[..<equals])
      let attached = String(firstToken[firstToken.index(after: equals)...])
      let remaining = Array(tokens.dropFirst())
      values = attached.isEmpty && !remaining.isEmpty ? remaining : [attached] + remaining
    } else {
      keyword = firstToken
      values = Array(tokens.dropFirst())
    }
    guard !keyword.isEmpty else {
      return ParsedLine(keyword: "__invalid__", values: [], remainder: "", span: try SSHSourceSpan(sourceID: source, startLine: line, endLine: line))
    }
    return ParsedLine(keyword: keyword.lowercased(), values: values, remainder: literalRemainder(raw), span: try SSHSourceSpan(sourceID: source, startLine: line, endLine: line))
  }

  private mutating func resolve(_ pattern: String, relativeTo directory: URL) -> [URL] {
    let expanded = pattern.hasPrefix("~/") ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(pattern.dropFirst(2))).path : pattern
    let absolute = expanded.hasPrefix("/") ? expanded : directory.appendingPathComponent(expanded).path
    guard absolute.contains("*") || absolute.contains("?") else { return FileManager.default.fileExists(atPath: absolute) ? [URL(fileURLWithPath: absolute).standardizedFileURL] : [] }
    let components = Array(URL(fileURLWithPath: absolute).standardizedFileURL.pathComponents.dropFirst())
    var matches: [URL] = []
    expandGlob(from: URL(fileURLWithPath: "/"), components: components, index: 0, matches: &matches)
    return matches.sorted { $0.path < $1.path }
  }

  private mutating func expandGlob(
    from directory: URL,
    components: [String],
    index: Int,
    matches: inout [URL]
  ) {
    guard matches.count <= SSHImportLimits.maxOccurrences, index < components.count else { return }
    let component = components[index]
    let candidates: [URL]
    if component.contains("*") || component.contains("?") {
      let expression = "^" + NSRegularExpression.escapedPattern(for: component)
        .replacingOccurrences(of: "\\*", with: ".*")
        .replacingOccurrences(of: "\\?", with: ".") + "$"
      guard let regex = try? NSRegularExpression(pattern: expression) else { return }
      var filtered: [URL] = []
      guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: nil,
        options: [.skipsSubdirectoryDescendants]
      ) else { return }
      while let entry = enumerator.nextObject() as? URL {
        globTraversalVisits += 1
        if globTraversalVisits > SSHImportLimits.maxOccurrences { globTraversalExceeded = true; return }
        if regex.firstMatch(in: entry.lastPathComponent, range: NSRange(entry.lastPathComponent.startIndex..., in: entry.lastPathComponent)) != nil { filtered.append(entry) }
      }
      candidates = filtered
        .sorted { $0.path < $1.path }
    } else {
      globTraversalVisits += 1
      if globTraversalVisits > SSHImportLimits.maxOccurrences { globTraversalExceeded = true; return }
      candidates = [directory.appendingPathComponent(component)]
    }
    for candidate in candidates where matches.count <= SSHImportLimits.maxOccurrences {
      if index == components.count - 1 {
        if FileManager.default.fileExists(atPath: candidate.path) { matches.append(candidate.standardizedFileURL) }
      } else {
        expandGlob(from: candidate, components: components, index: index + 1, matches: &matches)
      }
    }
  }

  private func literalRemainder(_ raw: String) -> String {
    var index = raw.startIndex
    while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
    while index < raw.endIndex, !raw[index].isWhitespace, raw[index] != "=" { index = raw.index(after: index) }
    while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
    if index < raw.endIndex, raw[index] == "=" {
      index = raw.index(after: index)
      while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
    }
    var result = "", quote: Character?, escaped = false
    while index < raw.endIndex {
      let character = raw[index]
      if escaped { result.append(character); escaped = false } else if character == "\\" { result.append(character); escaped = true } else if let activeQuote = quote {
        result.append(character)
        if character == activeQuote { quote = nil }
      } else if character == "\"" || character == "'" {
        quote = character
        result.append(character)
      } else if character == "#" { break } else { result.append(character) }
      index = raw.index(after: index)
    }
    return result.trimmingCharacters(in: .whitespaces)
  }

  private func literal(_ values: [String], reason: SSHImportReasonCode, into reasons: inout [SSHImportReasonCode]) -> String? {
    guard values.count == 1, let value = values.first, !value.isEmpty, !hasExpansion(value) else { reasons.append(reason); return nil }
    return value
  }
  private func hasExpansion(_ value: String) -> Bool { value.contains("%") || value.contains("$") }
  private func hasLocalCommandExpansion(_ value: String) -> Bool {
    var quote: Character?, escaped = false
    for character in value {
      if escaped { escaped = false; continue }
      if character == "\\" { escaped = true; continue }
      if let activeQuote = quote {
        if character == activeQuote { quote = nil } else if activeQuote == "\"", character == "$" || character == "%" { return true }
        continue
      }
      if character == "'" || character == "\"" { quote = character; continue }
      if character == "$" || character == "%" { return true }
    }
    return false
  }
  private func blockSpan(_ block: HostBlock) throws -> SSHSourceSpan {
    try SSHSourceSpan(sourceID: block.declaration.span.sourceID, startLine: block.declaration.span.startLine, endLine: block.endLine)
  }
  private func isUnsupportedSelector(_ selectors: [String]) -> Bool {
    selectors.count != 1 || selectors[0].contains("*") || selectors[0].contains("?")
      || selectors[0].hasPrefix("!")
  }
  private func resourceIdentity(for url: URL) -> String {
    guard let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeIdentifierKey]),
      let identifier = values.fileResourceIdentifier
    else { return "path:\(url.standardizedFileURL.path)" }
    return "resource:\(String(describing: values.volumeIdentifier)):\(String(describing: identifier))"
  }
  private func yesNo(_ values: [String], reasons: inout [SSHImportReasonCode]) -> SSHYesNo? {
    guard values.count == 1, let value = SSHYesNo(rawValue: values[0].lowercased()) else { reasons.append(.unsupportedOption); return nil }; return value
  }
  private func unique(_ values: [SSHImportReasonCode]) -> [SSHImportReasonCode] { values.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
  private func stableID(_ provenance: SSHProfileSourceProvenance, ordinal: UInt64) -> UUID {
    var bytes = [UInt8](repeating: 0, count: 16)
    for (index, byte) in (provenance.sourceID + "\0" + provenance.hostSelector + "\0" + String(provenance.declaration.startLine) + "\0" + String(ordinal)).utf8.enumerated() { bytes[index % 16] = bytes[index % 16] &* 31 &+ byte }
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }
  private mutating func appendRejection(_ span: SSHSourceSpan, _ reasons: [SSHImportReasonCode]) throws { outcomes.append(.rejected(try SSHImportRejection(location: span, reasonCodes: unique(reasons)))) }
  private mutating func reject(block: HostBlock?, fallbackURL: URL, reason: SSHImportReasonCode) throws { try appendRejection(block?.declaration.span ?? SSHSourceSpan(sourceID: fallbackURL.path, startLine: 1, endLine: 1), [reason]) }
  private mutating func failOccurrence(_ block: HostBlock?, at url: URL, root: Bool, reason: SSHImportReasonCode) throws { if root { throw RootError.failure(.resourceLimitExceeded) }; try reject(block: block, fallbackURL: url, reason: reason) }
}

private struct LimitError: Error {}
