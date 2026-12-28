import Foundation

enum JSONCPreprocessorError: Error {
  case unterminatedBlockComment
}

struct JSONCPreprocessor {
  func preprocess(_ source: String) throws -> String {
    var output = ""
    var index = source.startIndex
    var inString = false
    var escaped = false

    while index < source.endIndex {
      let character = source[index]
      let nextIndex = source.index(after: index)

      if escaped {
        output.append(character)
        escaped = false
        index = nextIndex
        continue
      }

      if character == "\\" {
        output.append(character)
        escaped = inString
        index = nextIndex
        continue
      }

      if character == "\"" {
        inString.toggle()
        output.append(character)
        index = nextIndex
        continue
      }

      if character == "/", !inString, nextIndex < source.endIndex {
        let next = source[nextIndex]
        if next == "/" {
          index = source.index(after: nextIndex)
          while index < source.endIndex, !Self.isLineEnd(source[index]) {
            index = source.index(after: index)
          }
          if index < source.endIndex {
            output.append(source[index])
            index = source.index(after: index)
          }
          continue
        }

        if next == "*" {
          index = source.index(after: nextIndex)
          var closed = false
          while index < source.endIndex {
            let current = source[index]
            let afterCurrent = source.index(after: index)
            if current == "*", afterCurrent < source.endIndex, source[afterCurrent] == "/" {
              index = source.index(after: afterCurrent)
              closed = true
              break
            }
            if Self.isLineEnd(current) {
              output.append(current)
            }
            index = afterCurrent
          }
          guard closed else {
            throw JSONCPreprocessorError.unterminatedBlockComment
          }
          continue
        }
      }

      output.append(character)
      index = nextIndex
    }

    return output
  }

  /// `\r\n` is a single `Character`, so comparing with `\n` alone misses it.
  private static func isLineEnd(_ character: Character) -> Bool {
    character == "\n" || character == "\r\n"
  }
}
