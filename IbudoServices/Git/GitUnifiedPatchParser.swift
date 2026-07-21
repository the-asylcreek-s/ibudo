import Foundation
import IbudoCore

public struct GitUnifiedPatchParser: Sendable {
  public init() {}

  public func parse(
    _ data: Data,
    lane: DiffLaneIdentity,
    generation: Int,
    isTruncated: Bool = false,
    renderPolicy: DiffRenderPolicy
  ) -> GitUnifiedPatchResult {
    guard !isTruncated else {
      return GitUnifiedPatchResult(files: [], classification: .truncated)
    }
    guard let source = String(data: data, encoding: .utf8) else {
      return GitUnifiedPatchResult(files: [], classification: .containsFallback)
    }

    let sections = splitSections(source)
    let files = sections.enumerated().map { index, section in
      parseSection(
        section,
        fileID: "\(lane.rawValue):\(generation):\(index)",
        lane: lane,
        renderPolicy: renderPolicy
      )
    }
    return GitUnifiedPatchResult(
      files: files,
      classification: files.contains { $0.fallback != nil } ? .containsFallback : .complete
    )
  }

  private func splitSections(_ source: String) -> [String] {
    var sections: [String] = []
    var current: [Substring] = []
    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("diff --git "), !current.isEmpty {
        sections.append(current.joined(separator: "\n"))
        current.removeAll(keepingCapacity: true)
      }
      if line.hasPrefix("diff --git ") || !current.isEmpty {
        current.append(line)
      }
    }
    if !current.isEmpty { sections.append(current.joined(separator: "\n")) }
    return sections
  }

  private func parseSection(
    _ section: String,
    fileID: String,
    lane: DiffLaneIdentity,
    renderPolicy: DiffRenderPolicy
  ) -> DiffFile {
    let lines = section.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let headerPaths = lines.first.map(parseDiffHeader) ?? (nil, nil)
    var oldPath = headerPaths.0
    var newPath = headerPaths.1
    var status = DiffFileStatus.modified
    var isBinary = false
    var hasModeChange = false
    var isSubmodule = false
    var malformed = false

    for line in lines.dropFirst() {
      if line.hasPrefix("rename from ") {
        oldPath = decodePath(String(line.dropFirst("rename from ".count)))
        status = .renamed
      } else if line.hasPrefix("rename to ") {
        newPath = decodePath(String(line.dropFirst("rename to ".count)))
      } else if line.hasPrefix("copy from ") {
        oldPath = decodePath(String(line.dropFirst("copy from ".count)))
        status = .copied
      } else if line.hasPrefix("copy to ") {
        newPath = decodePath(String(line.dropFirst("copy to ".count)))
      } else if line.hasPrefix("new file mode ") {
        status = .added
      } else if line.hasPrefix("deleted file mode ") {
        status = .deleted
      } else if line.hasPrefix("old mode ") || line.hasPrefix("new mode ") {
        hasModeChange = true
        status = .typeChanged
      } else if line.contains(" 160000") || line.contains("Subproject commit ") {
        isSubmodule = true
      } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
        isBinary = true
      } else if line.hasPrefix("--- ") {
        let value = parseMarkerPath(String(line.dropFirst(4)))
        if value != nil { oldPath = value }
      } else if line.hasPrefix("+++ ") {
        let value = parseMarkerPath(String(line.dropFirst(4)))
        if value != nil { newPath = value }
      }
    }

    let displayPath = newPath ?? oldPath ?? "unknown"
    let parsedHunks = parseHunks(lines, fileID: fileID)
    let modeOnly = hasModeChange && parsedHunks.hunks.isEmpty
    malformed = parsedHunks.malformed
    let stats = DiffStats(
      additions: parsedHunks.hunks.flatMap(\.lines).filter { $0.kind == .addition }.count,
      deletions: parsedHunks.hunks.flatMap(\.lines).filter { $0.kind == .deletion }.count
    )
    let measurements = measurementsFor(
      section: section, lineCount: lines.count, maximumLineBytes: lines.map(\.utf8.count).max() ?? 0
    )
    let size = renderPolicy.budget.classify(measurements)
    let requiresFallback =
      isBinary || modeOnly || isSubmodule || malformed || size.sizeClass == .unrenderable
    let reasons = size.reasons + (isBinary ? [.binary] : [])
    let fallback =
      requiresFallback
      ? fallbackFor(
        section,
        reason: fallbackReason(
          isBinary: isBinary,
          modeOnly: modeOnly,
          isSubmodule: isSubmodule,
          malformed: malformed,
          sizeClass: size.sizeClass
        ),
        limit: renderPolicy.boundedFallbackBytes
      ) : nil

    return DiffFile(
      fileID: fileID,
      displayPath: displayPath,
      oldDisplayPath: oldPath == displayPath ? nil : oldPath,
      status: status,
      stats: stats,
      language: language(for: displayPath),
      isBinary: isBinary,
      isGenerated: false,
      sizeClass: requiresFallback
        ? maxSizeClass(size.sizeClass, isBinary: isBinary) : size.sizeClass,
      sizeReasons: reasons,
      hunks: requiresFallback ? nil : parsedHunks.hunks,
      fallback: fallback,
      lane: lane
    )
  }

  private func parseHunks(_ lines: [String], fileID: String) -> (hunks: [DiffHunk], malformed: Bool)
  {
    var hunks: [DiffHunk] = []
    var index = 0
    var malformed = false
    while index < lines.count {
      guard lines[index].hasPrefix("@@") else {
        index += 1
        continue
      }
      guard let header = parseHunkHeader(lines[index]) else {
        malformed = true
        index += 1
        continue
      }
      let hunkID = "\(fileID):hunk:\(hunks.count)"
      var oldLine = header.old.start
      var newLine = header.new.start
      var diffLines: [DiffLine] = []
      index += 1
      while index < lines.count, !lines[index].hasPrefix("@@"),
        !lines[index].hasPrefix("diff --git ")
      {
        let line = lines[index]
        let lineID = "\(hunkID):line:\(diffLines.count)"
        if line.hasPrefix("+") {
          diffLines.append(
            DiffLine(
              lineID: lineID, kind: .addition, oldLineNumber: nil,
              newLineNumber: newLine, content: String(line.dropFirst())))
          newLine += 1
        } else if line.hasPrefix("-") {
          diffLines.append(
            DiffLine(
              lineID: lineID, kind: .deletion, oldLineNumber: oldLine,
              newLineNumber: nil, content: String(line.dropFirst())))
          oldLine += 1
        } else if line.hasPrefix(" ") {
          diffLines.append(
            DiffLine(
              lineID: lineID, kind: .context, oldLineNumber: oldLine,
              newLineNumber: newLine, content: String(line.dropFirst())))
          oldLine += 1
          newLine += 1
        } else if line.hasPrefix("\\ No newline") {
          diffLines.append(
            DiffLine(
              lineID: lineID, kind: .noNewline, oldLineNumber: nil,
              newLineNumber: nil, content: line))
        } else if !line.isEmpty {
          malformed = true
        }
        index += 1
      }
      if oldLine - header.old.start != header.old.count
        || newLine - header.new.start != header.new.count
      {
        malformed = true
      }
      hunks.append(
        DiffHunk(
          hunkID: hunkID,
          header: header.header,
          oldRange: header.old,
          newRange: header.new,
          lines: diffLines
        ))
    }
    return (hunks, malformed)
  }

  private func parseHunkHeader(_ line: String) -> (old: DiffRange, new: DiffRange, header: String)?
  {
    let pattern = #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: ?(.*))?$"#
    guard let expression = try? NSRegularExpression(pattern: pattern),
      let match = expression.firstMatch(
        in: line, range: NSRange(line.startIndex..., in: line)),
      let oldStart = integer(match, group: 1, in: line),
      let newStart = integer(match, group: 3, in: line)
    else { return nil }
    return (
      DiffRange(start: oldStart, count: integer(match, group: 2, in: line) ?? 1),
      DiffRange(start: newStart, count: integer(match, group: 4, in: line) ?? 1),
      line
    )
  }

  private func integer(_ match: NSTextCheckingResult, group: Int, in source: String) -> Int? {
    string(match, group: group, in: source).flatMap(Int.init)
  }

  private func string(_ match: NSTextCheckingResult, group: Int, in source: String) -> String? {
    let range = match.range(at: group)
    guard range.location != NSNotFound, let swiftRange = Range(range, in: source) else {
      return nil
    }
    return String(source[swiftRange])
  }

  private func parseDiffHeader(_ line: String) -> (String?, String?) {
    let source = String(line.dropFirst("diff --git ".count))
    if source.hasPrefix("a/"), let separator = source.range(of: " b/") {
      let oldPath = String(source[..<separator.lowerBound])
      let newPath = String(source[separator.upperBound...])
      return (
        stripPrefix(decodePath(oldPath), prefix: "a/"),
        stripPrefix(decodePath("b/" + newPath), prefix: "b/")
      )
    }
    let values = shellWords(source)
    guard values.count >= 2 else { return (nil, nil) }
    return (stripPrefix(values[0], prefix: "a/"), stripPrefix(values[1], prefix: "b/"))
  }

  private func shellWords(_ source: String) -> [String] {
    var words: [String] = []
    var current = ""
    var quoted = false
    var escaped = false
    for character in source {
      if escaped {
        current.append("\\")
        current.append(character)
        escaped = false
      } else if character == "\\", quoted {
        escaped = true
      } else if character == "\"" {
        quoted.toggle()
      } else if character == " ", !quoted {
        if !current.isEmpty {
          words.append(decodePath(current))
          current = ""
        }
      } else {
        current.append(character)
      }
    }
    if !current.isEmpty { words.append(decodePath(current)) }
    return words
  }

  private func parseMarkerPath(_ value: String) -> String? {
    let markerPath = markerPathToken(value)
    guard markerPath != "/dev/null" else { return nil }
    let decoded = decodePath(markerPath)
    return stripPrefix(decoded, prefix: decoded.hasPrefix("a/") ? "a/" : "b/")
  }

  private func markerPathToken(_ value: String) -> String {
    guard value.hasPrefix("\"") else {
      return String(value.prefix { $0 != "\t" })
    }
    var escaped = false
    for index in value.indices.dropFirst() {
      let character = value[index]
      if escaped {
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == "\"" {
        return String(value[...index])
      }
    }
    return value
  }

  private func decodePath(_ rawValue: String) -> String {
    var value = rawValue
    if value.hasPrefix("\"") && value.hasSuffix("\"") {
      value.removeFirst()
      value.removeLast()
    }
    var bytes: [UInt8] = []
    var index = value.startIndex
    while index < value.endIndex {
      guard value[index] == "\\" else {
        bytes.append(contentsOf: String(value[index]).utf8)
        index = value.index(after: index)
        continue
      }
      let first = value.index(after: index)
      guard first < value.endIndex else { break }
      let remaining = value[first...]
      let octal = remaining.prefix(3)
      if octal.count == 3, octal.allSatisfy({ $0 >= "0" && $0 <= "7" }),
        let byte = UInt8(octal, radix: 8)
      {
        bytes.append(byte)
        index = value.index(first, offsetBy: 3)
      } else {
        let escaped = value[first]
        if escaped == "t" {
          bytes.append(9)
        } else if escaped == "n" {
          bytes.append(10)
        } else {
          bytes.append(contentsOf: String(escaped).utf8)
        }
        index = value.index(after: first)
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private func stripPrefix(_ value: String, prefix: String) -> String {
    value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
  }

  private func fallbackFor(_ section: String, reason: String, limit: Int) -> DiffFallback {
    let data = Data(section.utf8)
    let bounded = data.prefix(max(0, limit))
    return .boundedRawPatch(
      content: String(decoding: bounded, as: UTF8.self),
      availableBytes: bounded.count,
      totalBytes: data.count,
      isTruncated: bounded.count < data.count
    )
  }

  private func fallbackReason(
    isBinary: Bool,
    modeOnly: Bool,
    isSubmodule: Bool,
    malformed: Bool,
    sizeClass: DiffSizeClass
  ) -> String {
    if isBinary { return "binary" }
    if isSubmodule { return "submodule" }
    if modeOnly { return "mode_only" }
    if malformed { return "parse_failed" }
    if sizeClass == .unrenderable { return "bounded" }
    return "metadata"
  }

  private func measurementsFor(
    section: String,
    lineCount: Int,
    maximumLineBytes: Int
  ) -> DiffDocumentMeasurements {
    DiffDocumentMeasurements(
      sourceBytes: section.utf8.count,
      fileCount: 1,
      lineCount: lineCount,
      maximumLineBytes: maximumLineBytes
    )
  }

  private func maxSizeClass(_ sizeClass: DiffSizeClass, isBinary: Bool) -> DiffSizeClass {
    if sizeClass == .unrenderable { return .unrenderable }
    return isBinary ? .unrenderable : .large
  }

  private func language(for path: String) -> String? {
    let suffix = URL(fileURLWithPath: path).pathExtension.lowercased()
    return suffix.isEmpty ? nil : suffix
  }
}
