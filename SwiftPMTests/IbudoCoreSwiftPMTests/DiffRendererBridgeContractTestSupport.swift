import Foundation
import IbudoCore

extension DiffRendererBridgeContractSwiftPMTests {
  func requestFile() -> DiffFile {
    DiffFile(
      fileID: "file-1", displayPath: "Feature.swift", oldDisplayPath: nil,
      status: .modified, stats: DiffStats(additions: 0, deletions: 0), language: "swift",
      isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [], hunks: [],
      fallback: nil, lane: .unstaged)
  }

  func roundTrip<Value: Codable>(_ value: Value) throws -> Value {
    try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
  }

  func sortedJSON<Value: Encodable>(_ value: Value) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
  }

  func addingAuthority(to data: Data, objectContaining marker: String) throws -> Data {
    var value = try JSONSerialization.jsonObject(with: data)
    _ = addAuthority(to: &value, objectContaining: marker)
    return try JSONSerialization.data(withJSONObject: value)
  }

  func addAuthority(to value: inout Any, objectContaining marker: String) -> Bool {
    if var object = value as? [String: Any] {
      if object[marker] != nil {
        object["futureAuthority"] = true
        value = object
        return true
      }
      for key in object.keys.sorted() {
        var child = object[key] as Any
        if addAuthority(to: &child, objectContaining: marker) {
          object[key] = child
          value = object
          return true
        }
      }
    }
    if var array = value as? [Any] {
      for index in array.indices {
        var child = array[index]
        if addAuthority(to: &child, objectContaining: marker) {
          array[index] = child
          value = array
          return true
        }
      }
    }
    return false
  }

  func replacingFirstValue(
    in data: Data,
    forKey key: String,
    with replacement: Any
  ) throws -> Data {
    var value = try JSONSerialization.jsonObject(with: data)
    _ = replaceFirstValue(in: &value, forKey: key, with: replacement)
    return try JSONSerialization.data(withJSONObject: value)
  }

  func replaceFirstValue(in value: inout Any, forKey key: String, with replacement: Any) -> Bool {
    if var object = value as? [String: Any] {
      if object[key] != nil {
        object[key] = replacement
        value = object
        return true
      }
      for childKey in object.keys.sorted() {
        var child = object[childKey] as Any
        if replaceFirstValue(in: &child, forKey: key, with: replacement) {
          object[childKey] = child
          value = object
          return true
        }
      }
    }
    if var array = value as? [Any] {
      for index in array.indices {
        var child = array[index]
        if replaceFirstValue(in: &child, forKey: key, with: replacement) {
          array[index] = child
          value = array
          return true
        }
      }
    }
    return false
  }
}
