import Foundation
import XCTest
@testable import IbudoCore

final class GitConflictDocumentSwiftPMTests: XCTestCase {
  func testEachActionPreservesUnrelatedBytesAndExcludesBase() throws {
    let prefix = "é\t untouched\r\n"
    let suffix = "tail without newline"
    let source = prefix + "<<<<<<< HEAD\nours\n||||||| base\nancestor\n=======\ntheirs\n>>>>>>> topic\n" + suffix
    let document = try GitConflictDocument.parse(Data(source.utf8))
    let region = try XCTUnwrap(document.regions.first)
    XCTAssertEqual(region.currentLabel, "HEAD")
    XCTAssertEqual(region.incomingLabel, "topic")
    XCTAssertEqual(region.lineRange, 2..<9)
    XCTAssertEqual(region.currentLineRange, 3..<4)
    XCTAssertEqual(region.incomingLineRange, 7..<8)
    XCTAssertEqual(document.data.subdata(in: try XCTUnwrap(region.baseRange)), Data("ancestor\n".utf8))
    for (action, content) in [(GitConflictResolutionAction.current, "ours\n"), (.incoming, "theirs\n"), (.both, "ours\ntheirs\n")] {
      let result = try document.replacing(regionID: region.id, with: action)
      XCTAssertEqual(result, Data((prefix + content + suffix).utf8))
      XCTAssertTrue(try GitConflictDocument.parse(result).regions.isEmpty)
    }
  }

  func testMultipleRegionsReparseAfterImmediateEdit() throws {
    let block = "<<<<<<<\nleft\n=======\nright\n>>>>>>>\n"
    let document = try GitConflictDocument.parse(Data((block + "middle\n" + block).utf8))
    XCTAssertEqual(document.regions.count, 2)
    XCTAssertEqual(document.regions.map(\.id), [0, block.utf8.count + 7])
    let edited = try document.replacing(regionID: document.regions[0].id, with: .current)
    let reparsed = try GitConflictDocument.parse(edited)
    XCTAssertEqual(reparsed.regions.count, 1)
    XCTAssertEqual(try reparsed.replacing(regionID: reparsed.regions[0].id, with: .incoming), Data("left\nmiddle\nright\n".utf8))
  }

  func testVariableWidthCRLFAndFinalMarkerWithoutNewline() throws {
    let source = "<<<<<<<<<< ours\r\nA\r\n==========\r\nB\r\n>>>>>>>>>> theirs"
    let document = try GitConflictDocument.parse(Data(source.utf8))
    XCTAssertEqual(try document.replacing(regionID: 0, with: .both), Data("A\r\nB\r\n".utf8))
  }

  func testZdiff3SharedContextAndEmptySides() throws {
    let source = "shared before\n<<<<<<< ours\n||||||| base\nold\n=======\n>>>>>>> theirs\nshared after"
    let document = try GitConflictDocument.parse(Data(source.utf8))
    for action in GitConflictResolutionAction.allCases {
      XCTAssertEqual(try document.replacing(regionID: document.regions[0].id, with: action), Data("shared before\nshared after".utf8))
    }
  }

  func testRejectsMalformedNestedTruncatedAndAmbiguousMarkers() {
    let invalid = [
      "<<<<<<< ours\na\n", "=======\n", ">>>>>>> theirs\n", "||||||| base\n",
      "<<<<<<<\n<<<<<<<\n=======\n>>>>>>>\n",
      "<<<<<<<\na\n========\nb\n>>>>>>>\n",
      "<<<<<<<\na\n=======\nb\n|||||||\nc\n>>>>>>>\n",
      "<<<<<<<\na\n=======\nb\n=======\n>>>>>>>\n",
      "<<<<<<<\na\n|||||||\nx\n|||||||\ny\n=======\nb\n>>>>>>>\n",
      "<<<<<<<\na\n======= extra\nb\n>>>>>>>\n", "<<<<<<<literal\n"
    ]
    for source in invalid {
      XCTAssertThrowsError(try GitConflictDocument.parse(Data(source.utf8)), source) { error in
        guard case GitConflictDocumentError.malformedMarkers = error else {
          return XCTFail("Unexpected error: \(error)")
        }
      }
    }
  }

  func testTextValidationLimitsAndUnknownRegion() throws {
    XCTAssertThrowsError(try GitConflictDocument.parse(Data([0]))) { XCTAssertEqual($0 as? GitConflictDocumentError, .binary) }
    XCTAssertThrowsError(try GitConflictDocument.parse(Data([255]))) { XCTAssertEqual($0 as? GitConflictDocumentError, .notUTF8) }
    XCTAssertThrowsError(try GitConflictDocument.parse(Data("ab".utf8), byteLimit: 1)) { XCTAssertEqual($0 as? GitConflictDocumentError, .tooLarge) }
    let document = try GitConflictDocument.parse(Data("normal\ntext".utf8))
    XCTAssertTrue(document.regions.isEmpty)
    XCTAssertThrowsError(try document.replacing(regionID: 0, with: .both)) { XCTAssertEqual($0 as? GitConflictDocumentError, .unknownRegion) }
  }

  func testExplicitSmallMarkerWidthAndMismatches() throws {
    // git merge-file -p --diff3 --marker-size=3 -L ours -L base -L theirs
    let source = "<<< ours\nours\n||| base\nbase\n===\ntheirs\n>>> theirs\n"
    let document = try GitConflictDocument.parse(Data(source.utf8), expectedMarkerWidth: 3)
    XCTAssertEqual(try document.replacing(regionID: 0, with: .both), Data("ours\ntheirs\n".utf8))
    for width in [1, 2, 4, 7] {
      XCTAssertThrowsError(try GitConflictDocument.parse(Data(source.utf8), expectedMarkerWidth: width))
    }
    for width in [0, -1, 1025] {
      XCTAssertThrowsError(try GitConflictDocument.parse(Data(), expectedMarkerWidth: width)) {
        XCTAssertEqual($0 as? GitConflictDocumentError, .invalidMarkerWidth)
      }
    }
  }

  func testOrdinaryPunctuationAroundAndInsideConfiguredConflict() throws {
    let prefix = "> quoted text\n| table |\n=\n"
    let current = "> current quote\n| current table |\n=\n"
    let incoming = "> incoming quote\n| incoming table |\n=\n"
    let source = prefix + "<<<<<<< ours\n" + current + "=======\n" + incoming + ">>>>>>> theirs\n" + prefix
    let document = try GitConflictDocument.parse(Data(source.utf8), expectedMarkerWidth: 7)
    XCTAssertEqual(document.regions.count, 1)
    XCTAssertEqual(
      try document.replacing(regionID: document.regions[0].id, with: .both),
      Data((prefix + current + incoming + prefix).utf8))
    XCTAssertTrue(try GitConflictDocument.parse(Data(prefix.utf8), expectedMarkerWidth: 7).regions.isEmpty)
  }

  func testDataSliceHasZeroBasedRanges() throws {
    let bytes = Data("skip<<<<<<<\na\n=======\nb\n>>>>>>>\n".utf8)
    let document = try GitConflictDocument.parse(bytes.dropFirst(4))
    XCTAssertEqual(document.regions.first?.id, 0)
    XCTAssertEqual(try document.replacing(regionID: 0, with: .both), Data("a\nb\n".utf8))
  }
}
