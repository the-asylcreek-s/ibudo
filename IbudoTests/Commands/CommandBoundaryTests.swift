import XCTest

final class CommandBoundaryTests: XCTestCase {
  func testIbudoCommandsOnlyImportsFoundationAndCore() throws {
    let allowedModules = Set(["Foundation", "IbudoCore"])
    let root = repositoryRoot().appendingPathComponent("IbudoCommands")
    let files = try swiftFiles(in: root)

    XCTAssertFalse(files.isEmpty)
    for file in files {
      let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      let importedModules = Set(importedModules(in: source))

      XCTAssertTrue(
        importedModules.isSubset(of: allowedModules),
        "\(file) imports \(importedModules.subtracting(allowedModules).sorted())")
    }
  }

  func testIbudoStorageDoesNotImportIbudoCommands() throws {
    let root = repositoryRoot().appendingPathComponent("IbudoStorage")
    let files = try swiftFiles(in: root)

    XCTAssertFalse(files.isEmpty)
    for file in files {
      let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      XCTAssertFalse(
        forbiddenImport(in: source, modules: ["IbudoCommands"]),
        "\(file) must not import IbudoCommands")
    }
  }

  func testIbudoCommandsDoesNotImportIbudoStorage() throws {
    let root = repositoryRoot().appendingPathComponent("IbudoCommands")
    let files = try swiftFiles(in: root)

    XCTAssertFalse(files.isEmpty)
    for file in files {
      let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      XCTAssertFalse(
        forbiddenImport(in: source, modules: ["IbudoStorage"]),
        "\(file) must not import IbudoStorage")
    }
  }

  func testGhosttyImportsAreLimitedToTerminalRuntimeSources() throws {
    let root = repositoryRoot()
    let swiftFiles = try FileManager.default.subpathsOfDirectory(atPath: root.path)
      .filter { path in
        path.hasSuffix(".swift") && !path.hasPrefix("vendor/")
      }

    let offenders = try swiftFiles.filter { path in
      guard !path.hasPrefix("IbudoTerminalRuntime/") else {
        return false
      }

      let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      let modules = importedModules(in: source)
      return modules.contains("GhosttyKit") || modules.contains("GhosttyTerminal")
    }

    XCTAssertEqual(offenders, [])
  }

  func testForbiddenImportScannerMatchesTypedImportsAndIgnoresCommentsAndStrings() {
    let source = """
      // import SwiftUI
      let text = "import AppKit"
      import struct SwiftUI.Color
      """

    XCTAssertTrue(forbiddenImport(in: source, modules: ["SwiftUI"]))
    XCTAssertFalse(forbiddenImport(in: source, modules: ["AppKit"]))
  }

  func testForbiddenImportScannerMatchesLetImports() {
    XCTAssertTrue(
      forbiddenImport(in: "import let AppKit.NSAppKitVersionNumber", modules: ["AppKit"]))
  }

  func testForbiddenImportScannerMatchesAttributedAndSemicolonSeparatedImports() {
    XCTAssertTrue(forbiddenImport(in: "@preconcurrency import AppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "@_implementationOnly import AppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "import SwiftUI; import Foundation", modules: ["SwiftUI"]))
    XCTAssertTrue(forbiddenImport(in: "import Foundation; import AppKit", modules: ["AppKit"]))
  }

  func testForbiddenImportScannerMatchesAccessLevelImports() {
    XCTAssertTrue(forbiddenImport(in: "internal import AppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "public import AppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "@preconcurrency public import AppKit", modules: ["AppKit"]))
  }

  func testForbiddenImportScannerMatchesMultilineImports() {
    XCTAssertTrue(forbiddenImport(in: "import\nAppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "public import\nAppKit", modules: ["AppKit"]))
    XCTAssertTrue(forbiddenImport(in: "public import struct\nAppKit.NSView", modules: ["AppKit"]))
  }

  private func forbiddenImport(in source: String, modules: Set<String>) -> Bool {
    importedModules(in: source).contains { modules.contains($0) }
  }

  private func importedModules(in source: String) -> [String] {
    let tokens = importTokens(in: sanitizedImportsSource(source))
    return tokens.indices.compactMap {
      importedModule(in: tokens, startingAt: $0)
    }
  }

  private func importedModule(in tokens: [String], startingAt startIndex: Int) -> String? {
    var index = startIndex
    let accessModifiers: Set<String> = [
      "private", "fileprivate", "internal", "package", "public", "open",
    ]

    while index < tokens.endIndex {
      let token = tokens[index]
      if token.hasPrefix("@") {
        index += 1
        continue
      }

      if accessModifiers.contains(token) {
        index += 1
        continue
      }

      break
    }

    guard index < tokens.endIndex, tokens[index] == "import" else { return nil }
    index += 1

    let importKinds: Set<String> = [
      "class", "struct", "enum", "protocol", "func", "var", "let", "typealias",
    ]
    if index < tokens.endIndex, importKinds.contains(tokens[index]) {
      index += 1
    }

    guard index < tokens.endIndex, tokens[index] != ";" else { return nil }
    return tokens[index].split(separator: ".", maxSplits: 1).first.map(String.init)
  }

  private func importTokens(in source: String) -> [String] {
    let result = source.reduce(into: (tokens: [String](), current: "")) { result, character in
      if character == ";" {
        if !result.current.isEmpty {
          result.tokens.append(result.current)
          result.current = ""
        }
        result.tokens.append(";")
      } else if character.isWhitespace {
        if !result.current.isEmpty {
          result.tokens.append(result.current)
          result.current = ""
        }
      } else {
        result.current.append(character)
      }
    }

    if result.current.isEmpty {
      return result.tokens
    }

    return result.tokens + [result.current]
  }

  private func sanitizedImportsSource(_ source: String) -> String {
    var sanitizer = SourceImportSanitizer(source: source)
    return sanitizer.sanitizedSource()
  }

  private func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func swiftFiles(in root: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: root.path)
      .filter { $0.hasSuffix(".swift") }
      .sorted()
  }
}

private struct SourceImportSanitizer {
  enum SourceState {
    case code
    case lineComment
    case blockComment(depth: Int)
    case string
    case multilineString
  }

  let source: String
  var output = ""
  var index: String.Index
  var state = SourceState.code

  init(source: String) {
    self.source = source
    index = source.startIndex
  }

  mutating func sanitizedSource() -> String {
    while index < source.endIndex {
      consumeCharacter()
    }

    return output
  }

  private func starts(with text: String) -> Bool {
    source[index...].hasPrefix(text)
  }

  private mutating func advance(_ count: Int) {
    for _ in 0..<count {
      index = source.index(after: index)
    }
  }

  private mutating func consumeCharacter() {
    let character = source[index]

    switch state {
    case .code:
      consumeCode(character)
    case .lineComment:
      consumeLineComment(character)
    case .blockComment(let depth):
      consumeBlockComment(character, depth: depth)
    case .string:
      consumeString(character)
    case .multilineString:
      consumeMultilineString(character)
    }
  }

  private mutating func consumeCode(_ character: Character) {
    if starts(with: "//") {
      output += "  "
      advance(2)
      state = .lineComment
    } else if starts(with: "/*") {
      output += "  "
      advance(2)
      state = .blockComment(depth: 1)
    } else if starts(with: "\"\"\"") {
      output += "   "
      advance(3)
      state = .multilineString
    } else if character == "\"" {
      output += " "
      advance(1)
      state = .string
    } else {
      output.append(character)
      advance(1)
    }
  }

  private mutating func consumeLineComment(_ character: Character) {
    output.append(character == "\n" ? "\n" : " ")
    advance(1)
    if character == "\n" {
      state = .code
    }
  }

  private mutating func consumeBlockComment(_ character: Character, depth: Int) {
    if starts(with: "/*") {
      output += "  "
      advance(2)
      state = .blockComment(depth: depth + 1)
    } else if starts(with: "*/") {
      output += "  "
      advance(2)
      state = depth == 1 ? .code : .blockComment(depth: depth - 1)
    } else {
      output.append(character == "\n" ? "\n" : " ")
      advance(1)
    }
  }

  private mutating func consumeString(_ character: Character) {
    if character == "\\" {
      output += " "
      advance(1)
      consumeEscapedStringCharacter()
    } else if character == "\"" {
      output += " "
      advance(1)
      state = .code
    } else {
      output.append(character == "\n" ? "\n" : " ")
      advance(1)
    }
  }

  private mutating func consumeEscapedStringCharacter() {
    if index < source.endIndex {
      output += source[index] == "\n" ? "\n" : " "
      advance(1)
    }
  }

  private mutating func consumeMultilineString(_ character: Character) {
    if starts(with: "\"\"\"") {
      output += "   "
      advance(3)
      state = .code
    } else {
      output.append(character == "\n" ? "\n" : " ")
      advance(1)
    }
  }
}
