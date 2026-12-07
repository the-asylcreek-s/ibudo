import Foundation
import Testing

@testable import IbudoCore

@Suite("LinkTiming", .serialized)
struct LinkTimingSwiftPMTests {
  private let click = LinkTiming.Click(id: "abcd1234", side: .viewer, start: .now)

  @Test
  func lineCarriesClickSideAndMilliseconds() {
    let text = LinkTiming.line(
      click: click, step: "command_reply", t: .milliseconds(1500), dur: .milliseconds(42),
      extra: "code=ok")
    #expect(
      text == "ibudo.timing click=abcd1234 side=viewer step=command_reply t=1500 dur=42 code=ok")
  }

  @Test
  func clickReachesChildTasks() async {
    let id = await LinkTiming.$click.withValue(click) {
      await Task { LinkTiming.click?.id }.value
    }
    #expect(id == "abcd1234")
  }

  @Test
  func aClickWithNoPathBindsToTheFirstPreviewEventOnly() {
    let first = LinkTiming.begin(side: .owner)
    // The preview starts loading before the reply names its path.
    #expect(LinkTiming.previewLoadStarted(path: "/work/a.txt") != nil)
    LinkTiming.setPath("/work/b.txt", for: first)
    #expect(LinkTiming.boundPath(for: first) == "/work/a.txt")
    #expect(LinkTiming.previewLoadStarted(path: "/work/b.txt") == nil)

    // A new click starts unbound, and `setPath` binds it when no preview event came first.
    let second = LinkTiming.begin(side: .owner)
    #expect(LinkTiming.boundPath(for: second) == nil)
    LinkTiming.setPath("/work/b.txt", for: second)
    #expect(LinkTiming.boundPath(for: second) == "/work/b.txt")
    #expect(LinkTiming.previewLoadStarted(path: "/work/a.txt") == nil)
    #expect(LinkTiming.previewLoadStarted(path: "/work/b.txt") != nil)
  }

  @Test
  func aForgottenClickTakesNoLaterPreviewEvent() {
    let click = LinkTiming.begin(side: .owner)
    LinkTiming.forget(click)
    #expect(LinkTiming.previewLoadStarted(path: "/work/a.txt") == nil)
  }
}
