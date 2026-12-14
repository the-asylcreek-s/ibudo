import CryptoKit
import Foundation
import IbudoCore
import XCTest

@testable import IbudoDiffRuntime

/// Tokens must stay byte-identical to the pre-packed-bridge implementation, which these digests were taken from
/// (SHA-256 of `offset,length,color` lines), including UTF-16 offsets past non-ASCII text and surrogate pairs.
final class NativeSyntaxTokenEquivalenceSwiftPMTests: XCTestCase {
  private static let longASCIILine = "let long = \"" + String(repeating: "abcdefghij", count: 60) + "\""
  private struct Golden {
    let language: String
    let source: String
    let count: Int
    let digest: String

    init(_ language: String, _ source: String, _ count: Int, _ digest: String) {
      self.language = language
      self.source = source
      self.count = count
      self.digest = digest
    }
  }

  private let golden: [Golden] = [
    Golden("swift", "/* multiline\ncomment 👩🏽‍💻\n*/\nlet name = \"café\"\nfunc f(_ x: Int) -> String { \"é\\(x)\" }\n"
      + longASCIILine, 42, "cad1f8c04da123dc7705a49720144a1a51cccfecdac2e285891f96c64bbd77cc"),
    Golden("typescript", "const s: string = 'héllo 😀';\n// 注释\nfunction f<T>(x: T): T { return x; }",
      32, "9abac02b97bcc6945b5e36b1515a6a3503bc2ac9a97f39e765903934fc14cbb0"),
    Golden("go", "package main\n\n// 你好\nfunc main() {\n\tfmt.Println(\"héllo\")\n}",
      19, "08bd5abaddd58134163520c304ae95c685de69c6ffd4dd0e89b14c395ec12316"),
    Golden("rust", "fn main() {\n    let s = \"naïve 🦀\"; // ok\n    println!(\"{}\", s);\n}",
      28, "811c89b4b8b3178af181447e73945f854c62852b79a27c1cfd8bc333e2af4263"),
    Golden("json", "{\"name\": \"café\", \"emoji\": \"😀\", \"n\": [1, 2.5, null]}",
      35, "7a806b078a1c21b662bd15e1aee006cd2f9eeeab3e5bdbdcaef04189eb50baec"),
    Golden("html", "<!doctype html>\n<p class=\"a\">héllo 😀 <b>x</b></p>\n<script>let a = '☃';</script>",
      40, "38ccee608aa817d3f70a6de05aa7b4acd7ffa3c1eeeda7c4700bfa0b86cd5273"),
    Golden("swift", "let ascii = 1\nlet text = \"plain ascii only\" // comment\nstruct S { var x: Int }",
      24, "c1220f49e293dbdada5f9b0a07ae766b9d7946720ebeb80541f5b6a0af96feff"),
  ]

  func testTokensMatchThePreviousImplementationForAsciiAndUnicodeSources() async throws {
    let highlighter = NativeSyntaxHighlighter()
    for entry in golden {
      let tokens = try await NativeSyntaxTestSupport.highlight(entry.source, language: entry.language, using: highlighter)
      XCTAssertEqual(tokens.count, entry.count, entry.language)
      XCTAssertEqual(Self.digest(tokens), entry.digest, entry.language)
    }
  }

  func testStringLiteralTokenCoversTheNonAsciiTextExactly() async throws {
    let source = "let s = \"café 😀 x\""
    let tokens = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: NativeSyntaxHighlighter())
    let text = source as NSString
    let literal = try XCTUnwrap(tokens.first { text.substring(with: NSRange(location: $0.offset, length: $0.length)).contains("café") })
    XCTAssertTrue(text.substring(with: NSRange(location: literal.offset, length: literal.length)).contains("😀 x"))
  }

  private static func digest(_ tokens: [NativeSyntaxToken]) -> String {
    let text = tokens.map { "\($0.offset),\($0.length),\($0.color)" }.joined(separator: "\n")
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

enum NativeSyntaxTestSupport {
  /// Retries while a cold grammar's first tokenization times out, as the app's next request would.
  static func highlight(
    _ source: String, language: String, maxLine: Int? = nil, using highlighter: NativeSyntaxHighlighter,
    cached: ((Bool) -> Void)? = nil
  ) async throws -> [NativeSyntaxToken] {
    let deadline = ContinuousClock.now + .seconds(30)
    repeat {
      let recorder = NativeSyntaxTimingRecorder()
      do {
        let tokens = try await NativeSyntaxTimingRecorder.$current.withValue(recorder) {
          try await highlighter.highlight(source, language: language, maxLine: maxLine)
        }
        cached?(recorder.timing?.cached ?? false)
        return tokens
      } catch NativeSyntaxHighlighter.Failure.tokenizationTimedOut {}
    } while ContinuousClock.now < deadline
    throw NativeSyntaxHighlighter.Failure.tokenizationTimedOut
  }
}
