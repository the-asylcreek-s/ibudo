import Foundation

/// Canonical parser boundary: the headless Ghostty parser answers these queries, so
/// the native presentation parser must not answer them a second time.
final class LocalServerQueryFilter {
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
            case 0x5b: // CSI ends at its final byte.
                var index = cursor + 2
                while index < pending.count {
                    if (0x40...0x7e).contains(pending[index]) { end = index + 1; break }
                    index += 1
                }
            case 0x5d, 0x50, 0x58, 0x5e, 0x5f: // OSC, DCS, SOS, PM, APC strings.
                var index = cursor + 2
                while index < pending.count {
                    if kind == 0x5d && pending[index] == 0x07 { end = index + 1; break }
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
               sequence.dropFirst(2).starts(with: [0x37, 0x3b]) { // OSC 7;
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
            if [UInt8(0x6e), 0x63, 0x74].contains(final) { return true } // DSR, DA, window reports.
            return content.hasSuffix("$p") || (content.hasPrefix(">") && final == 0x71)
                || (content.hasPrefix("?") && final == 0x75)
        case 0x5d:
            let payload = content.replacingOccurrences(of: "\u{1b}\\", with: "")
                .replacingOccurrences(of: "\u{07}", with: "")
            let pieces = payload.split(separator: ";", omittingEmptySubsequences: false)
            let colorOperations: Set<String> = ["4", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19"]
            if pieces.first == "52" { // The server denies clipboard reads with an empty reply.
                return pieces.count == 3 && pieces[1].utf8.count <= 1 && pieces[2] == "?"
            }
            return pieces.first.map { colorOperations.contains(String($0)) } == true && pieces.contains("?")
        case 0x50:
            return content.hasPrefix("$q") || content.hasPrefix("+q")
        default:
            return false
        }
    }
}
