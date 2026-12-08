import Foundation

enum SSHCredentialPrivacySourceAnalyzer {
  private static let sensitiveIdentifiers: Set<String> = [
    "administratorPassword", "kSecValueData", "loginPassword", "privateKeyPassphrase",
    "secret", "secretValue",
  ]
  private static let sinkTokens = [
    "ActionPayload", "ActionRequest", "DatabaseValue", "FileHandle", "FileManager",
    "JSONEncoder", "Logger(", "NSPasteboard", "ProcessInfo", "PropertyListEncoder",
    "StatementArguments", "UserDefaults", "accessibilityHelp(",
    "accessibilityLabel(", "accessibilityValue(", "argv", "backup", "cache", "crash",
    "dump(", "environment", "export", "fatalError(", "os_log", "print(", "restoration",
    "runtimeTrace", "RuntimeTraceRecorder", ".execute(", ".insert(", ".persist(",
    ".save(", ".setString(", ".update(", ".write(",
  ]

  /// A pasted secret must reach the pane's PTY, which the local server owns. This one
  /// statement hands it over on a private socket whose peer is verified by code signature.
  /// The match is exact so that any other use, or a change here, is reviewed again.
  private static let approvedServerDelivery = (
    file: "IbudoTerminalRuntime/SSH/SSHProtectedOwnerConnection.swift",
    statement:
      "guard Self.writeFrame(secret, descriptor: descriptor) else { return .failedMayBePartial }",
    // Compared with whitespace removed, because the call spans two lines.
    socketWrite:
      "letwritten=Darwin.write(descriptor,bytes.baseAddress?.advanced(by:offset),bytes.count-offset)"
  )

  private struct Callable {
    let name: String
    let parameters: [String]
    let body: String
  }

  static func inspectSourcePolicy() throws -> SSHCredentialPrivacySourceEvidence {
    let fixtures = try SSHCredentialPrivacyProductionSources.load()
    let matches = inspectSourcePolicy(fixtures: fixtures).map { "\($0.file):\($0.line)" }
    return SSHCredentialPrivacySourceEvidence(
      inspectedSourceCount: fixtures.count,
      inspectedSourceRoots: SSHCredentialPrivacyProductionSources.roots,
      inspectedSourceFiles: Set(fixtures.keys),
      forbiddenSourceMatches: matches.sorted())
  }

  static func inspectSourcePolicy(
    fixtures: [String: String]
  ) -> [SSHCredentialPrivacySourceMatch] {
    let entries = Array(fixtures)
    if entries.count <= 4 {
      return entries.flatMap { file, source in
        matches(file: file, source: source)
      }.sorted { ($0.file, $0.line) < ($1.file, $1.line) }
    }
    let lock = NSLock()
    var collected: [SSHCredentialPrivacySourceMatch] = []
    DispatchQueue.concurrentPerform(iterations: entries.count) { index in
      let (file, source) = entries[index]
      let found = matches(file: file, source: source)
      guard !found.isEmpty else { return }
      lock.lock()
      collected.append(contentsOf: found)
      lock.unlock()
    }
    return collected.sorted { ($0.file, $0.line) < ($1.file, $1.line) }
  }

  private static func matches(file: String, source: String) -> [SSHCredentialPrivacySourceMatch] {
    guard sensitiveIdentifiers.contains(where: { source.range(of: $0, options: .literal) != nil })
    else { return [] }

    let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let tainted = propagatedSensitiveIdentifiers(lines)
    let callables = callableDefinitions(in: source)
    let summaries = sinkParameterSummaries(callables)
    return statements(lines).compactMap { statement in
      let statementIdentifiers = identifiers(in: statement.text)
      let reachesDirectSink =
        isForbiddenSink(statement.text)
        && !tainted.isDisjoint(with: statementIdentifiers)
      let reachesWrapper = callables.contains { callable in
        guard let sinkParameters = summaries[callable.name], !sinkParameters.isEmpty,
          statement.text.contains(callable.name)
        else {
          return false
        }
        return calls(named: callable.name, in: statement.text).contains { arguments in
          sinkParameters.contains { index in
            index < arguments.count
              && !tainted.isDisjoint(with: identifiers(in: arguments[index]))
          }
        }
      }
      guard reachesDirectSink || reachesWrapper else { return nil }
      if file == approvedServerDelivery.file,
        statement.text.trimmingCharacters(in: .whitespacesAndNewlines)
          == approvedServerDelivery.statement,
        serverDeliveryHelperOnlyWritesToSocket(callables, summaries)
      {
        return nil
      }
      return SSHCredentialPrivacySourceMatch(file: file, line: statement.line)
    }
  }

  /// The approval covers the socket write alone, so the helper may not gain another sink.
  private static func serverDeliveryHelperOnlyWritesToSocket(
    _ callables: [Callable], _ summaries: [String: Set<Int>]
  ) -> Bool {
    callables.filter { $0.name == "writeFrame" }.allSatisfy { helper in
      let lines = helper.body.split(separator: "\n", omittingEmptySubsequences: false)
        .map(String.init)
      let onlySocketWrites = statements(lines).allSatisfy {
        !isForbiddenSink($0.text)
          || $0.text.filter { !$0.isWhitespace } == approvedServerDelivery.socketWrite
      }
      let callsNoOtherSink = callables.allSatisfy { target in
        target.name == helper.name || summaries[target.name, default: []].isEmpty
          || calls(named: target.name, in: helper.body).isEmpty
      }
      return onlySocketWrites && callsNoOtherSink
    }
  }

  private static func sinkParameterSummaries(
    _ callables: [Callable]
  ) -> [String: Set<Int>] {
    let bodies = callables.map { callable in
      let lines = callable.body.split(separator: "\n", omittingEmptySubsequences: false)
        .map(String.init)
      let directSinkIdentifiers = statements(lines).reduce(into: Set<String>()) {
        result, statement in
        if isForbiddenSink(statement.text) {
          result.formUnion(identifiers(in: statement.text))
        }
      }
      return (lines: lines, directSinkIdentifiers: directSinkIdentifiers)
    }
    var summaries: [String: Set<Int>] = [:]
    var changed = true
    while changed {
      changed = false
      for (callable, body) in zip(callables, bodies) {
        for (index, parameter) in callable.parameters.enumerated() {
          guard !summaries[callable.name, default: []].contains(index) else { continue }
          if parameter == "purpose", callable.body.contains("SecureField(") {
            continue
          }
          let aliases = propagatedSensitiveIdentifiers(body.lines, seeds: [parameter])
          let direct = !aliases.isDisjoint(with: body.directSinkIdentifiers)
          let indirect = callables.contains { target in
            guard let targetSummary = summaries[target.name], !targetSummary.isEmpty else {
              return false
            }
            return calls(named: target.name, in: callable.body).contains { arguments in
              targetSummary.contains { targetIndex in
                targetIndex < arguments.count
                  && !aliases.isDisjoint(with: identifiers(in: arguments[targetIndex]))
              }
            }
          }
          if direct || indirect, summaries[callable.name, default: []].insert(index).inserted {
            changed = true
          }
        }
      }
    }
    return summaries
  }

  private static func isForbiddenSink(_ statement: String) -> Bool {
    let matchedTokens = sinkTokens.filter { token in
      if token == "ActionPayload" || token == "ActionRequest" {
        return identifiers(in: statement).contains(token)
      }
      return statement.contains(token)
    }
    let presentsText =
      statement.range(
        of: #"(?:^|[^A-Za-z0-9_])Text\s*\("#,
        options: .regularExpression) != nil
    guard !matchedTokens.isEmpty || presentsText else { return false }
    if matchedTokens == [".insert("],
      !["Database", "database", "db", "record"].contains(where: statement.contains)
    {
      return false
    }
    if statement.contains("accessibilityValue("), statement.contains(".isEmpty"),
      statement.contains("\"Empty\""), statement.contains("\"Entered\"")
    {
      return false
    }
    if presentsText,
      statement.contains(".fieldLabel") || statement.contains(".rawValue")
    {
      return false
    }
    return !statement.contains("SSHCredentialKeychainStore")
      && !statement.contains("security.add(")
      && !statement.contains("security.update(")
      && !statement.contains("keychain.add(")
      && !statement.contains("keychain.replace(")
  }

  private static func propagatedSensitiveIdentifiers(
    _ lines: [String],
    seeds: Set<String> = sensitiveIdentifiers
  ) -> Set<String> {
    var tainted = seeds
    var changed = true
    while changed {
      changed = false
      for line in lines {
        guard let assignment = line.firstIndex(of: "=") else { continue }
        let left = String(line[..<assignment])
        let right = String(line[line.index(after: assignment)...])
        guard !tainted.isDisjoint(with: identifiers(in: right)),
          let target = declarationTarget(in: left),
          !["let", "var"].contains(target),
          tainted.insert(target).inserted
        else { continue }
        changed = true
      }
    }
    return tainted
  }

  private static func callableDefinitions(in source: String) -> [Callable] {
    functionDefinitions(in: source) + closureDefinitions(in: source)
  }

  private static func functionDefinitions(in source: String) -> [Callable] {
    let pattern = #"func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)[^{]*\{"#
    return regexMatches(pattern, in: source).compactMap { match in
      guard let nameRange = Range(match.range(at: 1), in: source),
        let parametersRange = Range(match.range(at: 2), in: source),
        let matchRange = Range(match.range, in: source),
        let opening = source[matchRange].lastIndex(of: "{"),
        let body = balancedBody(in: source, openingBrace: opening)
      else { return nil }
      return Callable(
        name: String(source[nameRange]),
        parameters: parameterNames(String(source[parametersRange])),
        body: body)
    }
  }

  private static func closureDefinitions(in source: String) -> [Callable] {
    let pattern = #"(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\{\s*([^\n{]*?)\s+in\b"#
    return regexMatches(pattern, in: source).compactMap { match in
      guard let nameRange = Range(match.range(at: 1), in: source),
        let parametersRange = Range(match.range(at: 2), in: source),
        let matchRange = Range(match.range, in: source),
        let opening = source[matchRange].firstIndex(of: "{"),
        let body = balancedBody(in: source, openingBrace: opening)
      else { return nil }
      return Callable(
        name: String(source[nameRange]),
        parameters: closureParameterNames(String(source[parametersRange])),
        body: body)
    }
  }

  private static func regexMatches(_ pattern: String, in source: String) -> [NSTextCheckingResult] {
    let expression = try! NSRegularExpression(pattern: pattern)
    return expression.matches(
      in: source, range: NSRange(source.startIndex..<source.endIndex, in: source))
  }

  private static func balancedBody(in source: String, openingBrace: String.Index) -> String? {
    var depth = 0
    var cursor = openingBrace
    while cursor < source.endIndex {
      switch source[cursor] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 {
          return String(source[source.index(after: openingBrace)..<cursor])
        }
      default: break
      }
      cursor = source.index(after: cursor)
    }
    return nil
  }

  private static func parameterNames(_ source: String) -> [String] {
    splitTopLevel(source).compactMap { parameter in
      let declaration = parameter.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
      let names = declaration.split(whereSeparator: \.isWhitespace).map(String.init)
      return names.last.map { $0 == "_" ? names.first ?? $0 : $0 }
    }
  }

  private static func closureParameterNames(_ source: String) -> [String] {
    splitTopLevel(source).compactMap { parameter in
      parameter.split(separator: ":", maxSplits: 1).first.map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
  }

  private static func calls(named name: String, in source: String) -> [[String]] {
    guard source.range(of: name, options: .literal) != nil else { return [] }
    let expression = try! NSRegularExpression(
      pattern: "\\b\(NSRegularExpression.escapedPattern(for: name))\\s*\\(")
    let matches = expression.matches(
      in: source, range: NSRange(source.startIndex..<source.endIndex, in: source))
    return matches.compactMap { match in
      guard let range = Range(match.range, in: source),
        let opening = source[range].lastIndex(of: "(")
      else { return nil }
      guard let arguments = balancedParentheses(in: source, opening: opening) else {
        return nil
      }
      return splitTopLevel(arguments).map { argument in
        guard let colon = argument.firstIndex(of: ":") else { return argument }
        return String(argument[argument.index(after: colon)...])
      }
    }
  }

  private static func balancedParentheses(in source: String, opening: String.Index) -> String? {
    var depth = 0
    var cursor = opening
    while cursor < source.endIndex {
      switch source[cursor] {
      case "(": depth += 1
      case ")":
        depth -= 1
        if depth == 0 { return String(source[source.index(after: opening)..<cursor]) }
      default: break
      }
      cursor = source.index(after: cursor)
    }
    return nil
  }

  private static func splitTopLevel(_ source: String) -> [String] {
    var result: [String] = []
    var start = source.startIndex
    var depth = 0
    for index in source.indices {
      let character = source[index]
      if "([{<".contains(character) { depth += 1 }
      if ")]}>".contains(character) { depth -= 1 }
      if character == ",", depth == 0 {
        result.append(String(source[start..<index]))
        start = source.index(after: index)
      }
    }
    let tail = String(source[start...])
    if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(tail) }
    return result
  }

  private static func statements(_ lines: [String]) -> [(line: Int, text: String)] {
    var result: [(Int, String)] = []
    var start = 1
    var current = ""
    var depth = 0
    for (offset, line) in lines.enumerated() {
      if current.isEmpty { start = offset + 1 }
      current += line + "\n"
      depth += line.filter { "([".contains($0) }.count
      depth -= line.filter { ")]".contains($0) }.count
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if depth <= 0, !trimmed.hasSuffix(","), !trimmed.hasSuffix("=") {
        result.append((start, current))
        current = ""
        depth = 0
      }
    }
    if !current.isEmpty { result.append((start, current)) }
    return result
  }

  private static func identifiers(in source: String) -> Set<String> {
    let expression = try! NSRegularExpression(pattern: "[A-Za-z_][A-Za-z0-9_]*")
    let range = NSRange(source.startIndex..<source.endIndex, in: source)
    return Set(
      expression.matches(in: source, range: range).compactMap { match in
        Range(match.range, in: source).map { String(source[$0]) }
      })
  }

  private static func declarationTarget(in source: String) -> String? {
    source.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init).last
  }
}
