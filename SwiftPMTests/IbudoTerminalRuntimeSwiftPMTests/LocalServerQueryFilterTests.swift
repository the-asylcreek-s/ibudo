import Foundation
import Testing

@testable import IbudoTerminalRuntime

struct LocalServerQueryFilterTests {
  @Test func dropsQueriesAndKeepsOtherOutputAcrossChunkSplits() {
    let output =
      "a\u{1b}[31mred\u{1b}[6n\u{1b}[c\u{1b}[18t\u{1b}[2$p\u{1b}[>q\u{1b}[?u\u{1b}[1;2H"
      + "\u{1b}]11;?\u{07}\u{1b}]0;title\u{07}\u{1b}P$qm\u{1b}\\é\u{1b}[?1049h"
    let expected = "a\u{1b}[31mred\u{1b}[1;2H\u{1b}]0;title\u{07}é\u{1b}[?1049h"
    let bytes = Array(output.utf8)
    for size in 1...bytes.count {
      let filter = LocalServerQueryFilter()
      var result = Data()
      for start in stride(from: 0, to: bytes.count, by: size) {
        result += filter.receive(Data(bytes[start..<min(start + size, bytes.count)]))
      }
      #expect(String(decoding: result, as: UTF8.self) == expected, "chunk size \(size)")
      #expect(filter.filteredQueries == 8)
    }
  }

  @Test func dropsClipboardReadsButKeepsClipboardWritesAcrossChunkSplits() {
    let reads = "\u{1b}]52;c;?\u{07}\u{1b}]52;s;?\u{1b}\\\u{1b}]52;p;?\u{07}\u{1b}]52;;?\u{1b}\\"
    let writes = "\u{1b}]52;c;aGVsbG8=\u{07}\u{1b}]52;;aGVsbG8=\u{1b}\\\u{1b}]52;c;\u{07}"
    let output = "a" + reads + writes + "b"
    let expected = "a" + writes + "b"
    let bytes = Array(output.utf8)
    for size in 1...bytes.count {
      let filter = LocalServerQueryFilter()
      var result = Data()
      for start in stride(from: 0, to: bytes.count, by: size) {
        result += filter.receive(Data(bytes[start..<min(start + size, bytes.count)]))
      }
      #expect(String(decoding: result, as: UTF8.self) == expected, "chunk size \(size)")
      #expect(filter.filteredQueries == 4)
    }
  }

  /// The server owns mode 2031 reports. A viewer Ghostty that saw the mode enabled would send its
  /// own, possibly stale, report to the program on every scheme or configuration change.
  @Test func dropsMode2031FromModeSettingsAndKeepsOtherModesAcrossChunkSplits() {
    let output =
      "a\u{1b}[?2031h\u{1b}[?25l\u{1b}[?1049;2031;2004h\u{1b}[?2031;2026l\u{1b}[?2031l"
      + "\u{1b}[?20310h\u{1b}[2031h\u{1b}[?02031h\u{1b}[?;2031h\u{1b}[?2031$p\u{1b}[?2004hb"
    let expected =
      "a\u{1b}[?25l\u{1b}[?1049;2004h\u{1b}[?2026l\u{1b}[?20310h\u{1b}[2031h\u{1b}[?2004hb"
    let bytes = Array(output.utf8)
    for size in 1...bytes.count {
      let filter = LocalServerQueryFilter()
      var result = Data()
      for start in stride(from: 0, to: bytes.count, by: size) {
        result += filter.receive(Data(bytes[start..<min(start + size, bytes.count)]))
      }
      #expect(String(decoding: result, as: UTF8.self) == expected, "chunk size \(size)")
    }
  }

  @Test func reportsOwnerWorkingDirectoriesAcrossChunkSplits() {
    let first = "file://owner.local/repo/new%20name"
    let second = "file://owner.local/repo/next"
    let stream = "before\u{1b}]7;\(first)\u{07}\u{1b}]7;\(second)\u{1b}\\after"
    let bytes = Array(stream.utf8)
    for size in 1...bytes.count {
      let filter = LocalServerQueryFilter()
      var reports: [String] = []
      var output = Data()
      for start in stride(from: 0, to: bytes.count, by: size) {
        let chunk = Data(bytes[start..<min(start + size, bytes.count)])
        output += filter.receive(chunk, reportWorkingDirectory: { reports.append($0) })
      }
      #expect(reports == [first, second])
      #expect(output == Data(stream.utf8))
    }
  }

  /// The byte matcher must agree with the string matcher it replaced, whatever the chunking.
  @Test func matchesTheReferenceFilterOnMixedStreamsAndChunkings() {
    let tokens = [
      "plain text é 日本", "\u{1b}[31m", "\u{1b}[1;2H", "\u{1b}[6n", "\u{1b}[c", "\u{1b}[>c",
      "\u{1b}[18t",
      "\u{1b}[2$p", "\u{1b}[?25$p", "\u{1b}[>q", "\u{1b}[>1q", "\u{1b}[?u", "\u{1b}[?1u",
      "\u{1b}[5q",
      "\u{1b}[4;1p", "\u{1b}]4;1;?\u{07}", "\u{1b}]4;1;rgb:ff/00/00\u{07}",
      "\u{1b}]4;1;?;2;?\u{1b}\\",
      "\u{1b}]10;?\u{07}", "\u{1b}]11;?\u{1b}\\", "\u{1b}]19;?\u{07}", "\u{1b}]20;?\u{07}",
      "\u{1b}]04;?\u{07}", "\u{1b}]10;rgb:1/2/3\u{07}", "\u{1b}]10;rgb:1/2/3;?\u{07}",
      "\u{1b}]1;?\u{07}",
      "\u{1b}]52;c;?\u{07}", "\u{1b}]52;;?\u{1b}\\", "\u{1b}]52;cc;?\u{07}",
      "\u{1b}]52;c;Zm9v\u{07}",
      "\u{1b}]52;c;?;x\u{07}", "\u{1b}]0;title\u{07}", "\u{1b}]2;a;?b\u{07}",
      "\u{1b}]7;file://h/p\u{07}",
      "\u{1b}]7;file://h/q\u{1b}\\", "\u{1b}P$qm\u{1b}\\", "\u{1b}P+q544e\u{1b}\\",
      "\u{1b}P1;2|ab\u{1b}\\",
      "\u{1b}_Gi=1;OK\u{1b}\\", "\u{1b}^pm\u{1b}\\", "\u{1b}Xsos\u{1b}\\", "\u{1b}7", "\u{1b}M",
      "\u{1b}(B",
    ]
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    var stream = ""
    for _ in 0..<4_000 { stream += tokens[next(tokens.count)] }
    let bytes = Array(stream.utf8)
    for trial in 0..<12 {
      let reference = ReferenceQueryFilter()
      let filter = LocalServerQueryFilter()
      var expected = Data()
      var actual = Data()
      var expectedReports: [String] = []
      var actualReports: [String] = []
      var start = 0
      while start < bytes.count {
        let size = trial == 0 ? 1 : 1 + next(trial * 97)
        let chunk = Data(bytes[start..<min(start + size, bytes.count)])
        expected += reference.receive(chunk, reportWorkingDirectory: { expectedReports.append($0) })
        actual += filter.receive(chunk, reportWorkingDirectory: { actualReports.append($0) })
        start += size
      }
      #expect(actual == expected, "trial \(trial)")
      #expect(actualReports == expectedReports, "trial \(trial)")
      #expect(filter.filteredQueries == reference.filteredQueries, "trial \(trial)")
    }
  }

  @Test func passesPlainAndFormattedTextThroughUntouched() {
    let line = Data("\u{1b}[1;32mok\u{1b}[0m the quick brown fox 日本語\r\n".utf8)
    var input = Data()
    for _ in 0..<20_000 { input += line }
    let filter = LocalServerQueryFilter()
    var output = Data()
    for start in stride(from: 0, to: input.count, by: 65_536) {
      output += filter.receive(input[start..<min(start + 65_536, input.count)])
    }
    #expect(output == input)
    #expect(filter.filteredQueries == 0)
  }

  @Test func resetDropsAPartialSequence() {
    let filter = LocalServerQueryFilter()
    #expect(filter.receive(Data("a\u{1b}]11;".utf8)) == Data("a".utf8))
    filter.reset()
    #expect(filter.receive(Data("?\u{07}b".utf8)) == Data("?\u{07}b".utf8))
  }
}

/// Canonical parser boundary: the headless Ghostty parser answers these queries, so
/// the native presentation parser must not answer them a second time.
private final class ReferenceQueryFilter {
  private var pending = [UInt8]()
  private(set) var filteredQueries = 0
  private(set) var overflowCount = 0
  private let limit = 65_536

  func receive(_ data: Data, reportWorkingDirectory: ((String) -> Void)? = nil) -> Data {
    pending.append(contentsOf: data)
    var result = Data()
    var cursor = 0
    while cursor < pending.count {
      guard pending[cursor] == 0x1b else {
        let next = pending[cursor...].firstIndex(of: 0x1b) ?? pending.count
        result.append(contentsOf: pending[cursor..<next])
        cursor = next
        continue
      }
      guard cursor + 1 < pending.count else { break }
      let kind = pending[cursor + 1]
      var end: Int?
      switch kind {
      case 0x5b:  // CSI ends at its final byte.
        var index = cursor + 2
        while index < pending.count {
          if (0x40...0x7e).contains(pending[index]) {
            end = index + 1
            break
          }
          index += 1
        }
      case 0x5d, 0x50, 0x58, 0x5e, 0x5f:  // OSC, DCS, SOS, PM, APC strings.
        var index = cursor + 2
        while index < pending.count {
          if kind == 0x5d && pending[index] == 0x07 {
            end = index + 1
            break
          }
          if pending[index] == 0x1b && index + 1 < pending.count && pending[index + 1] == 0x5c {
            end = index + 2
            break
          }
          index += 1
        }
      default:
        end = cursor + 2
      }
      guard let end else {
        if pending.count - cursor > limit {
          // Preserve bytes instead of silently discarding an unbounded string.
          overflowCount += 1
          result.append(contentsOf: pending[cursor...])
          cursor = pending.count
        }
        break
      }
      // Only CSI reports can be queries; SGR and cursor movement dominate output.
      if kind == 0x5b, ![UInt8(0x6e), 0x63, 0x74, 0x70, 0x71, 0x75].contains(pending[end - 1]) {
        result.append(contentsOf: pending[cursor..<end])
        cursor = end
        continue
      }
      let sequence = Array(pending[cursor..<end])
      if let reportWorkingDirectory, kind == 0x5d,
        sequence.dropFirst(2).starts(with: [0x37, 0x3b])
      {  // OSC 7;
        let terminatorLength = sequence.last == 0x07 ? 1 : 2
        reportWorkingDirectory(
          String(decoding: sequence.dropFirst(4).dropLast(terminatorLength), as: UTF8.self)
        )
      }
      if isHandledQuery(sequence) {
        filteredQueries += 1
      } else {
        result.append(contentsOf: sequence)
      }
      cursor = end
    }
    pending.removeFirst(cursor)
    return result
  }

  private func isHandledQuery(_ bytes: [UInt8]) -> Bool {
    guard bytes.count >= 3 else { return false }
    let content = String(decoding: bytes.dropFirst(2), as: UTF8.self)
    switch bytes[1] {
    case 0x5b:
      guard let final = bytes.last else { return false }
      if [UInt8(0x6e), 0x63, 0x74].contains(final) { return true }  // DSR, DA, window reports.
      return content.hasSuffix("$p") || (content.hasPrefix(">") && final == 0x71)
        || (content.hasPrefix("?") && final == 0x75)
    case 0x5d:
      let payload = content.replacingOccurrences(of: "\u{1b}\\", with: "")
        .replacingOccurrences(of: "\u{07}", with: "")
      let pieces = payload.split(separator: ";", omittingEmptySubsequences: false)
      let colorOperations: Set<String> = [
        "4", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19",
      ]
      if pieces.first == "52" {  // The server denies clipboard reads with an empty reply.
        return pieces.count == 3 && pieces[1].utf8.count <= 1 && pieces[2] == "?"
      }
      return pieces.first.map { colorOperations.contains(String($0)) } == true
        && pieces.contains("?")
    case 0x50:
      return content.hasPrefix("$q") || content.hasPrefix("+q")
    default:
      return false
    }
  }
}
