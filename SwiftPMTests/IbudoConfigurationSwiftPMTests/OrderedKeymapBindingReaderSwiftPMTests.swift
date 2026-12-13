import Foundation
@testable import IbudoStorage
import Testing

@Suite("OrderedKeymapBindingReader")
struct OrderedKeymapBindingReaderSwiftPMTests {
  /// The first binding's shortcut, with `literal` as its raw JSON key.
  private func decodedKey(_ literal: String) throws -> String? {
    let source = "[{\"bindings\": {\(literal): \"a\"}}]"
    return try OrderedKeymapBindingReader().bindingOrders(from: source).first?.first?.shortcut
  }

  private func jsonSerializationDecoded(_ literal: String) throws -> String? {
    try JSONSerialization.jsonObject(with: Data(literal.utf8), options: [.fragmentsAllowed]) as? String
  }

  @Test(arguments: [
    #""plain""#,
    #""quote \" backslash \\ slash \/""#,
    #""line\nbreak\ttab\rreturn\bback\fform""#,
    #""Aé€""#,
    #""😀 pair""#,
    #""mixed 😀 A ünï""#,
    #""😀""#,
  ])
  func decodesEscapesLikeJSONSerialization(literal: String) throws {
    #expect(try decodedKey(literal) == (try jsonSerializationDecoded(literal)))
  }

  @Test(arguments: [
    #""\ud800""#,
    #""\ud800x""#,
    #""\udc00""#,
    #""\ud83dA""#,
    #""\x""#,
    #""\u12""#,
    #""\u12G4""#,
    #""\u０041""#,
    "\"raw\ttab\"",
    "\"raw\nnewline\"",
    "\"unterminated",
  ])
  func rejectsWhatJSONSerializationRejects(literal: String) {
    #expect(throws: (any Error).self) { try decodedKey(literal) }
  }

  @Test
  func escapedQuoteDoesNotEndTheString() throws {
    #expect(try decodedKey(#""say \"hi\" now""#) == #"say "hi" now"#)
  }
}
