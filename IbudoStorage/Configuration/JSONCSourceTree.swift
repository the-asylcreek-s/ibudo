import Foundation

/// A token-range tree for targeted edits. Trivia stays in the original source.
struct JSONCSourceTree {
  struct Member {
    let name: String
    let keyRange: Range<Int>
    let value: Node
    let comma: Int?
  }

  struct Node {
    let range: Range<Int>
    var members: [Member] = []
    var elements: [Node] = []
    var commas: [Int] = []
  }

  let bytes: [UInt8]
  private(set) var comments: [Range<Int>] = []
  private var index = 0

  init(source: String) { bytes = Array(source.utf8) }

  mutating func parse() throws -> Node {
    let result = try value()
    try trivia()
    guard index == bytes.count else { throw KeymapSourceEditError.invalidSource }
    return result
  }

  private mutating func value() throws -> Node {
    try trivia()
    let start = index
    guard index < bytes.count else { throw KeymapSourceEditError.invalidSource }
    switch bytes[index] {
    case UInt8(ascii: "{"), UInt8(ascii: "["):
      return try container()
    case UInt8(ascii: "\""):
      return Node(range: try string())
    default:
      let delimiters = Array("\t\n\r ,]}/".utf8)
      while index < bytes.count, !delimiters.contains(bytes[index]) { index += 1 }
      guard index > start else { throw KeymapSourceEditError.invalidSource }
      return Node(range: start..<index)
    }
  }

  private mutating func container() throws -> Node {
    let start = index
    let isObject = bytes[index] == UInt8(ascii: "{")
    let close = isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")
    index += 1
    var members: [Member] = []
    var elements: [Node] = []
    var commas: [Int] = []
    try trivia()
    while index < bytes.count, bytes[index] != close {
      var key: Range<Int>?
      var name = ""
      if isObject {
        let range = try string()
        key = range
        name =
          try JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed)
          as? String ?? ""
        try trivia()
        try consume(UInt8(ascii: ":"))
      }
      let child = try value()
      try trivia()
      let comma = index < bytes.count && bytes[index] == UInt8(ascii: ",") ? index : nil
      if let comma {
        commas.append(comma)
        index += 1
      }
      if let key {
        members.append(Member(name: name, keyRange: key, value: child, comma: comma))
      } else {
        elements.append(child)
      }
      try trivia()
      if comma == nil { break }
    }
    try consume(close)
    return Node(range: start..<index, members: members, elements: elements, commas: commas)
  }

  private mutating func string() throws -> Range<Int> {
    let start = index
    try consume(UInt8(ascii: "\""))
    while index < bytes.count {
      let byte = bytes[index]
      index += 1
      if byte == UInt8(ascii: "\"") { return start..<index }
      if byte == UInt8(ascii: "\\") { index += 1 }
    }
    throw KeymapSourceEditError.invalidSource
  }

  private mutating func consume(_ byte: UInt8) throws {
    guard index < bytes.count, bytes[index] == byte else {
      throw KeymapSourceEditError.invalidSource
    }
    index += 1
  }

  private mutating func trivia() throws {
    let slash = UInt8(ascii: "/")
    let star = UInt8(ascii: "*")
    let lineEnds = Array("\n\r".utf8)
    while index < bytes.count {
      if Array("\t\n\r ".utf8).contains(bytes[index]) {
        index += 1
        continue
      }
      guard bytes[index] == slash, index + 1 < bytes.count else { return }
      let start = index
      if bytes[index + 1] == slash {
        index += 2
        while index < bytes.count, !lineEnds.contains(bytes[index]) { index += 1 }
      } else if bytes[index + 1] == star {
        index += 2
        while index + 1 < bytes.count, !(bytes[index] == star && bytes[index + 1] == slash) {
          index += 1
        }
        guard index + 1 < bytes.count else { throw KeymapSourceEditError.invalidSource }
        index += 2
      } else {
        return
      }
      comments.append(start..<index)
    }
  }
}
