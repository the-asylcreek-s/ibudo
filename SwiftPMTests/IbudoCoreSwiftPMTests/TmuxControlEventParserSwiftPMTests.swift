import Foundation
import IbudoCore
import Testing

@Suite("TmuxControlEventParserSwiftPMTests")
struct TmuxControlEventParserSwiftPMTests {
  private func output(_ value: String, pane: String = "%1") -> Data {
    output(Array(value.utf8), pane: pane)
  }

  private func output(_ bytes: [UInt8], pane: String = "%1") -> Data {
    let escaped = bytes.map { byte in
      byte < 32 || byte > 126 || byte == 92
        ? String(format: "\\%03o", Int(byte)) : String(UnicodeScalar(byte))
    }.joined()
    return Data("%output \(pane) \(escaped)\n".utf8)
  }

  @Test
  func fragmentedControlAndOSCStreamsKeepPaneIdentityAndUnicode() {
    var parser = TmuxControlEventParser()
    let first = output("ordinary output\u{1B}]777;notify;Build ☃;done;with;semicolons")
    var events: [TmuxControlEvent] = []
    for byte in first { events += parser.consume(Data([byte]), nowNanoseconds: 1) }
    #expect(events.isEmpty)
    events += parser.consume(output("\u{1B}]9;other\u{07}", pane: "%2"), nowNanoseconds: 2)
    events += parser.consume(output("\u{1B}\\"), nowNanoseconds: 3)
    #expect(events == [
      .pane(paneID: "%2", kind: .desktopNotification(title: "", body: "other")),
      .pane(paneID: "%1", kind: .desktopNotification(title: "Build ☃", body: "done;with;semicolons"))
    ])
  }

  @Test
  func commandCompletionRequiresStartAndMeasuresEachPaneSeparately() {
    var parser = TmuxControlEventParser()
    #expect(parser.consume(output("\u{1B}]133;D;1\u{07}"), nowNanoseconds: 1).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}"), nowNanoseconds: 10).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}", pane: "%2"), nowNanoseconds: 20).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;D;7\u{07}"), nowNanoseconds: 100) == [
      .pane(paneID: "%1", kind: .commandFinished(exitCode: 7, durationNanos: 90))
    ])
    #expect(parser.consume(output("\u{1B}]133;D\u{1B}\\", pane: "%2"), nowNanoseconds: 120) == [
      .pane(paneID: "%2", kind: .commandFinished(exitCode: nil, durationNanos: 100))
    ])
    #expect(parser.consume(output("\u{1B}]133;D;0\u{07}"), nowNanoseconds: 130).isEmpty)
  }

  @Test
  func progressAndUnrelatedStringsNeverBecomeNotifications() {
    var parser = TmuxControlEventParser()
    let ignored = "\u{1B}]9;4;1;50\u{07}\u{1B}]777;other;title;body\u{07}"
      + "\u{1B}]8;;https://example.com\u{1B}\\ordinary"
      + "\u{1B}]9;\u{07}\u{1B}]777;notify;;\u{07}"
    #expect(parser.consume(output(ignored), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("\u{1B}]9;4 is a notification\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "4 is a notification"))
    ])
  }

  @Test
  func dcsWrappedAndOtherStringPayloadsAreIgnoredAcrossChunks() {
    var parser = TmuxControlEventParser()
    let wrapped = "\u{1B}Ptmux;\u{1B}\u{1B}]9;duplicate\u{1B}\u{1B}\\\u{1B}\\"
      + "\u{1B}_graphics\u{1B}]9;fake\u{07}\u{1B}\\"
    for byte in wrapped.utf8 {
      #expect(parser.consume(output([byte]), nowNanoseconds: 0).isEmpty)
    }
    #expect(parser.consume(output("\u{1B}]9;real\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "real"))
    ])
  }

  @Test
  func malformedOctalAndInvalidUTF8RecoverWithoutCombiningFragments() {
    var parser = TmuxControlEventParser()
    #expect(parser.consume(output("\u{1B}]9;incomplete"), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(Data("%output %1 \\999\n%output %1 \\03\n".utf8), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("body\u{07}"), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output([27, 93, 57, 59, 255, 7]), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("\u{1B}]9;valid\\path\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "valid\\path"))
    ])
  }

  @Test
  func oversizedOSCDiscardsUntilTerminatorThenRecovers() {
    var parser = TmuxControlEventParser(maximumOSCPayloadBytes: 8)
    let oversized = "\u{1B}]9;" + String(repeating: "x", count: 100)
    #expect(parser.consume(output(oversized), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("\u{1B}\\\u{1B}]9;ok\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "ok"))
    ])
  }

  @Test
  func oversizedControlLineDropsPartialPaneStateAndResumesAtNextLine() {
    var parser = TmuxControlEventParser(maximumControlLineBytes: 64)
    #expect(parser.consume(output("\u{1B}]9;partial"), nowNanoseconds: 0).isEmpty)
    let oversized = Data(("%output %1 " + String(repeating: "x", count: 500) + "\n").utf8)
    #expect(parser.consume(oversized, nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("tail\u{07}"), nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("\u{1B}]9;ok\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "ok"))
    ])
  }

  @Test
  func paneStateIsBoundedAndEvictsLeastRecentlyUsedPane() {
    var parser = TmuxControlEventParser(maximumPaneCount: 2)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}"), nowNanoseconds: 1).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}", pane: "%2"), nowNanoseconds: 2).isEmpty)
    #expect(parser.consume(output("touch"), nowNanoseconds: 3).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}", pane: "%3"), nowNanoseconds: 4).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;D;0\u{07}"), nowNanoseconds: 5) == [
      .pane(paneID: "%1", kind: .commandFinished(exitCode: 0, durationNanos: 4))
    ])
    #expect(parser.consume(output("\u{1B}]133;D;0\u{07}", pane: "%2"), nowNanoseconds: 6).isEmpty)
  }

  @Test
  func invalidExitClockReversalAndPromptResetDiscardCompletion() {
    var parser = TmuxControlEventParser()
    for end in ["D;invalid", "D;-1", "D;999999999999999999999999999", "A\u{07}\u{1B}]133;D;0"] {
      #expect(parser.consume(output("\u{1B}]133;C\u{07}"), nowNanoseconds: 10).isEmpty)
      #expect(parser.consume(output("\u{1B}]133;\(end)\u{07}"), nowNanoseconds: 20).isEmpty)
    }
    #expect(parser.consume(output("\u{1B}]133;C\u{07}"), nowNanoseconds: 10).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;D;0\u{07}"), nowNanoseconds: 9).isEmpty)
  }

  @Test
  func lifecycleNoticesShareTheBoundedStreamAndIgnoreSessionNames() {
    var parser = TmuxControlEventParser()
    let data = Data(("%begin 1 2 3\n%end 1 2 3\n%client-detached /dev/ttys123\n"
      + "%client-session-changed /dev/ttys456 $12 name with spaces\n"
      + "%client-session-changed /dev/ttys789 invalid name\n"
      + "%output invalid \\033]9;no\\007\n").utf8)
    var events: [TmuxControlEvent] = []
    for byte in data { events += parser.consume(Data([byte]), nowNanoseconds: 0) }
    #expect(events == [
      .clientDetached(name: "/dev/ttys123"),
      .clientSessionChanged(name: "/dev/ttys456", sessionID: "$12")
    ])
  }
  @Test
  func commandResponseOutputCannotMasqueradeAsEvents() {
    var parser = TmuxControlEventParser()
    let block = Data("%begin 1 2 3\n".utf8)
      + output("\u{1B}]9;fake\u{07}")
      + Data("%client-detached fake-client\n%end 1 2 3\n".utf8)
    #expect(parser.consume(block, nowNanoseconds: 0).isEmpty)
    #expect(parser.consume(output("\u{1B}]9;real\u{07}"), nowNanoseconds: 0) == [
      .pane(paneID: "%1", kind: .desktopNotification(title: "", body: "real"))
    ])
  }

  @Test
  func oversizedOSCInvalidatesAnIncompleteCommand() {
    var parser = TmuxControlEventParser(maximumOSCPayloadBytes: 10)
    #expect(parser.consume(output("\u{1B}]133;C\u{07}"), nowNanoseconds: 1).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;D;" + String(repeating: "0", count: 30) + "\u{07}"),
      nowNanoseconds: 2).isEmpty)
    #expect(parser.consume(output("\u{1B}]133;D;0\u{07}"), nowNanoseconds: 3).isEmpty)
  }

}
