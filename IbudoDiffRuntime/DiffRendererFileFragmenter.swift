import IbudoCore

struct DiffRendererFileFragmenter {
  let encodedBatchBytes: Int

  func fragments(
    _ file: DiffFile,
    startingSequence: Int,
    encodedBytes: ([DiffFile], Int) throws -> Int,
    fallback: () throws -> DiffFile
  ) throws -> [DiffFile] {
    guard try encodedBytes([file], startingSequence) > encodedBatchBytes else { return [file] }
    guard let hunks = file.hunks, !hunks.isEmpty, file.sizeClass != .unrenderable else {
      return [try fallback()]
    }
    var fragments: [DiffFile] = []
    var currentHunks: [DiffHunk] = []
    for hunk in hunks {
      let hunkFragment = fragment(file, hunks: [hunk])
      if try encodedBytes([hunkFragment], startingSequence + fragments.count) <= encodedBatchBytes {
        let candidate = fragment(file, hunks: currentHunks + [hunk])
        let candidateFits = try encodedBytes(
          [candidate], startingSequence + fragments.count
        ) <= encodedBatchBytes
        if currentHunks.isEmpty || candidateFits {
          currentHunks.append(hunk)
        } else {
          fragments.append(fragment(file, hunks: currentHunks))
          currentHunks = [hunk]
        }
        continue
      }
      if !currentHunks.isEmpty {
        fragments.append(fragment(file, hunks: currentHunks))
        currentHunks = []
      }
      guard try appendLineFragments(
        of: hunk,
        file: file,
        startingSequence: startingSequence,
        encodedBytes: encodedBytes,
        to: &fragments
      ) else {
        return [try fallback()]
      }
    }
    if !currentHunks.isEmpty { fragments.append(fragment(file, hunks: currentHunks)) }
    return fragments
  }

  private func appendLineFragments(
    of hunk: DiffHunk,
    file: DiffFile,
    startingSequence: Int,
    encodedBytes: ([DiffFile], Int) throws -> Int,
    to fragments: inout [DiffFile]
  ) throws -> Bool {
    var currentLines: [DiffLine] = []
    for line in hunk.lines {
      let candidate = fragment(file, hunks: [fragment(hunk, lines: currentLines + [line])])
      if try encodedBytes([candidate], startingSequence + fragments.count) <= encodedBatchBytes {
        currentLines.append(line)
        continue
      }
      guard !currentLines.isEmpty else { return false }
      fragments.append(fragment(file, hunks: [fragment(hunk, lines: currentLines)]))
      currentLines = [line]
      let singleLine = fragment(file, hunks: [fragment(hunk, lines: currentLines)])
      guard try encodedBytes(
        [singleLine], startingSequence + fragments.count
      ) <= encodedBatchBytes else { return false }
    }
    if !currentLines.isEmpty {
      fragments.append(fragment(file, hunks: [fragment(hunk, lines: currentLines)]))
    }
    return true
  }

  private func fragment(_ file: DiffFile, hunks: [DiffHunk]) -> DiffFile {
    DiffFile(
      fileID: file.fileID,
      displayPath: file.displayPath,
      oldDisplayPath: file.oldDisplayPath,
      status: file.status,
      stats: file.stats,
      language: file.language,
      isBinary: file.isBinary,
      isGenerated: file.isGenerated,
      sizeClass: file.sizeClass,
      sizeReasons: file.sizeReasons,
      hunks: hunks,
      fallback: file.fallback,
      lane: file.lane
    )
  }

  private func fragment(_ hunk: DiffHunk, lines: [DiffLine]) -> DiffHunk {
    DiffHunk(
      hunkID: hunk.hunkID,
      header: hunk.header,
      oldRange: hunk.oldRange,
      newRange: hunk.newRange,
      lines: lines
    )
  }
}
