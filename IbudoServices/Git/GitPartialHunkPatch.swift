import Foundation
import IbudoCore

/// Rebuilds a consecutive change block against the index side of a revalidated Git hunk.
enum GitPartialHunkPatch {
  private struct Line {
    var marker: Character
    let content: String
    var noNewline = false
  }

  static func make(file: DiffFile, hunk: DiffHunk, selectedIndices: Set<Int>) -> Data {
    let reverse = file.lane == .staged
    var lines: [(line: Line, selected: Bool)] = []
    for (index, line) in hunk.lines.enumerated() {
      if line.kind == .noNewline {
        if !lines.isEmpty { lines[lines.count - 1].line.noNewline = true }
        continue
      }
      let marker: Character
      switch line.kind {
      case .addition: marker = reverse ? "-" : "+"
      case .deletion: marker = reverse ? "+" : "-"
      default: marker = " "
      }
      lines.append((Line(marker: marker, content: line.content), selectedIndices.contains(index)))
    }
    let body = lines.compactMap { line, selected -> Line? in
      if selected || line.marker == " " { return line }
      // Keep changes outside the selected block as their current index contents.
      guard line.marker == "-" else { return nil }
      var context = line
      context.marker = " "
      return context
    }
    let oldCount = body.filter { $0.marker != "+" }.count
    let newCount = body.filter { $0.marker != "-" }.count
    let oldStart = reverse ? hunk.newRange.start : hunk.oldRange.start
    let newStart = oldStart + (oldCount == 0 ? 1 : newCount == 0 ? -1 : 0)
    let oldPath = quoted("a/" + file.displayPath)
    let newPath = quoted("b/" + file.displayPath)
    let patchHeader = ["diff --git \(oldPath) \(newPath)", "--- \(oldPath)", "+++ \(newPath)"]
    let range = "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    let rendered = body.flatMap { line -> [String] in
      let marker = String(line.marker)
      return [marker + line.content] + (line.noNewline ? ["\\ No newline at end of file"] : [])
    }
    return Data((patchHeader + [range] + rendered).joined(separator: "\n").appending("\n").utf8)
  }

  private static func quoted(_ path: String) -> String {
    "\"" + path.utf8.map { byte in
      if byte < 32 || byte >= 127 || byte == 34 || byte == 92 { return String(format: "\\%03o", Int(byte)) }
      return String(UnicodeScalar(byte))
    }.joined() + "\""
  }
}
