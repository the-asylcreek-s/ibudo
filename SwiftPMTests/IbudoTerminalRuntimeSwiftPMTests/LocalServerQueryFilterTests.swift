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
}
