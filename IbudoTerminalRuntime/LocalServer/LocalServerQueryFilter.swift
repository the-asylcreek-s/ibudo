import Foundation

/// Canonical parser boundary: the headless Ghostty parser answers these queries, so
/// the native presentation parser must not answer them a second time.
///
/// Matches raw bytes, so plain text and ordinary escape sequences allocate nothing per sequence.
/// Not thread safe; the owner serialises calls.
final class LocalServerQueryFilter: @unchecked Sendable {
  private var pending = [UInt8]()
  private(set) var filteredQueries = 0
  private(set) var overflowCount = 0
  private let limit = 65_536

  /// A lagging viewer's resync snapshot follows skipped output; drop any partial escape it left behind.
  func reset() {
    pending.removeAll()
    filteredQueries = 0
    overflowCount = 0
  }

  func receive(_ data: Data, reportWorkingDirectory: ((String) -> Void)? = nil) -> Data {
    guard pending.isEmpty else {
      pending.append(contentsOf: data)
      let (output, consumed) = pending.withUnsafeBufferPointer {
        let (output, consumed) = process($0, reportWorkingDirectory: reportWorkingDirectory)
        return (output ?? Data(UnsafeBufferPointer(rebasing: $0[..<consumed])), consumed)
      }
      pending.removeFirst(consumed)
      return output
    }
    // Common case: nothing carried over, so the chunk is scanned in place and only an
    // unfinished tail is copied. A chunk with nothing to drop is returned as is.
    let (output, consumed) = data.withUnsafeBytes { raw in
      process(raw.bindMemory(to: UInt8.self), reportWorkingDirectory: reportWorkingDirectory)
    }
    if consumed < data.count { pending.append(contentsOf: data.suffix(data.count - consumed)) }
    return output ?? (consumed == data.count ? data : data.prefix(consumed))
  }

  /// Returns the kept bytes, or `nil` when the bytes before `consumed` are all kept as they are.
  private func process(
    _ bytes: UnsafeBufferPointer<UInt8>, reportWorkingDirectory: ((String) -> Void)?
  ) -> (output: Data?, consumed: Int) {
    var result: Data?
    var kept = 0  // Start of the run of bytes not yet copied to `result`.
    var cursor = 0
    let count = bytes.count
    func replace(from start: Int, to end: Int, with replacement: [UInt8] = []) {
      if result == nil { result = Data(capacity: count) }
      result?.append(UnsafeBufferPointer(rebasing: bytes[kept..<start]))
      result?.append(contentsOf: replacement)
      kept = end
    }
    while cursor < count {
      guard bytes[cursor] == 0x1b else {
        guard let base = bytes.baseAddress,
          let next = memchr(base + cursor, 0x1b, count - cursor)
        else {
          cursor = count
          break
        }
        cursor = UnsafePointer<UInt8>(next.assumingMemoryBound(to: UInt8.self)) - base
        continue
      }
      guard cursor + 1 < count else { break }
      let kind = bytes[cursor + 1]
      var end: Int?
      switch kind {
      case 0x5b:  // CSI ends at its final byte.
        var index = cursor + 2
        while index < count {
          if (0x40...0x7e).contains(bytes[index]) {
            end = index + 1
            break
          }
          index += 1
        }
      case 0x5d, 0x50, 0x58, 0x5e, 0x5f:  // OSC, DCS, SOS, PM, APC strings.
        var index = cursor + 2
        while index < count {
          if kind == 0x5d && bytes[index] == 0x07 {
            end = index + 1
            break
          }
          if bytes[index] == 0x1b && index + 1 < count && bytes[index + 1] == 0x5c {
            end = index + 2
            break
          }
          index += 1
        }
      default:
        end = cursor + 2
      }
      guard let end else {
        if count - cursor > limit {
          // Preserve bytes instead of silently discarding an unbounded string.
          overflowCount += 1
          cursor = count
        }
        break
      }
      let sequence = UnsafeBufferPointer(rebasing: bytes[cursor..<end])
      // Only CSI reports can be queries; SGR and cursor movement dominate output.
      if kind == 0x5b, !Self.queryFinals.contains(sequence[sequence.count - 1]) {
        cursor = end
        continue
      }
      if let reportWorkingDirectory, kind == 0x5d, sequence.count >= 4, sequence[2] == 0x37,
        sequence[3] == 0x3b  // OSC 7;
      {
        let terminatorLength = sequence[sequence.count - 1] == 0x07 ? 1 : 2
        reportWorkingDirectory(
          String(
            decoding: UnsafeBufferPointer(
              rebasing: sequence[4..<max(4, sequence.count - terminatorLength)]),
            as: UTF8.self))
      }
      if Self.isHandledQuery(sequence) {
        filteredQueries += 1
        replace(from: cursor, to: end)
      } else if let stripped = Self.withoutColorSchemeReporting(sequence) {
        replace(from: cursor, to: end, with: stripped)
      }
      cursor = end
    }
    guard let result else { return (nil, cursor) }
    var output = result
    output.append(UnsafeBufferPointer(rebasing: bytes[kept..<cursor]))
    return (output, cursor)
  }

  private static let queryFinals: Set<UInt8> = [0x6e, 0x63, 0x74, 0x70, 0x71, 0x75, 0x68, 0x6c]  // n c t p q u h l

  /// The server owns mode 2031 and reports the size owner's scheme to the program. The viewer's
  /// Ghostty must not learn that the program enabled it, or it adds its own report, from its own
  /// scheme, on every scheme or configuration change.
  /// Returns the sequence without mode 2031 (empty when nothing else is left), or `nil` when it
  /// does not set or reset it.
  private static func withoutColorSchemeReporting(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
    let final = bytes[bytes.count - 1]
    guard bytes.count >= 4, bytes[1] == 0x5b, bytes[2] == 0x3f, final == 0x68 || final == 0x6c
    else { return nil }
    let content = bytes[3..<(bytes.count - 1)]
    // Cursor and synchronized-output toggles arrive every frame; leave them without allocating.
    guard content.count >= 4,
      (content.startIndex...(content.endIndex - 4)).contains(where: {
        content[$0] == 0x32 && content[$0 + 1] == 0x30 && content[$0 + 2] == 0x33
          && content[$0 + 3] == 0x31
      })
    else { return nil }
    let parameters = content.split(separator: 0x3b, omittingEmptySubsequences: false)
    func isColorScheme(_ parameter: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
      guard !parameter.isEmpty, parameter.allSatisfy({ (0x30...0x39).contains($0) }) else {
        return false
      }
      return parameter.drop(while: { $0 == 0x30 }).elementsEqual([0x32, 0x30, 0x33, 0x31])
    }
    guard parameters.contains(where: isColorScheme) else { return nil }
    let kept = parameters.filter { !$0.isEmpty && !isColorScheme($0) }
    guard !kept.isEmpty else { return [] }
    return [0x1b, 0x5b, 0x3f] + Array(kept.joined(separator: [0x3b])) + [final]
  }

  private static func isHandledQuery(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
    guard bytes.count >= 3 else { return false }
    switch bytes[1] {
    case 0x5b:
      let final = bytes[bytes.count - 1]
      if final == 0x6e || final == 0x63 || final == 0x74 { return true }  // DSR, DA, window reports.
      let content = bytes[2...]
      if final == 0x70, bytes.count >= 4, bytes[bytes.count - 2] == 0x24 { return true }  // $p
      return (content.first == 0x3e && final == 0x71) || (content.first == 0x3f && final == 0x75)
    case 0x5d:
      let terminator = bytes[bytes.count - 1] == 0x07 ? 1 : 2
      guard bytes.count - terminator >= 2 else { return false }
      return isHandledOSC(UnsafeBufferPointer(rebasing: bytes[2..<(bytes.count - terminator)]))
    case 0x50:
      // DECRQSS and XTGETTCAP requests.
      return bytes.count >= 4 && (bytes[2] == 0x24 || bytes[2] == 0x2b) && bytes[3] == 0x71
    default:
      return false
    }
  }

  /// `payload` is an OSC body without its introducer or terminator.
  private static func isHandledOSC(_ payload: UnsafeBufferPointer<UInt8>) -> Bool {
    var separators: [Int] = []
    for (index, byte) in payload.enumerated() where byte == 0x3b { separators.append(index) }
    let firstEnd = separators.first ?? payload.count
    let first = payload[0..<firstEnd]
    if first.elementsEqual([0x35, 0x32]) {  // The server denies clipboard reads with an empty reply.
      guard separators.count == 2 else { return false }
      return separators[1] - separators[0] - 1 <= 1 && payload.count - separators[1] - 1 == 1
        && payload[payload.count - 1] == 0x3f
    }
    guard isColorOperation(first) else { return false }
    var pieceStart = 0
    for boundary in separators + [payload.count] {
      if boundary - pieceStart == 1, payload[pieceStart] == 0x3f { return true }
      pieceStart = boundary + 1
    }
    return false
  }

  /// OSC 4 and 10-19, without leading zeros.
  private static func isColorOperation(_ digits: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
    switch digits.count {
    case 1: return digits.first == 0x34
    case 2: return digits.first == 0x31 && (0x30...0x39).contains(digits[digits.startIndex + 1])
    default: return false
    }
  }
}
