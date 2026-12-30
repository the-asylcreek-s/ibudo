import CoreGraphics
import IbudoCore
import Testing

struct PanePopupRowSwiftPMTests {
  private let screen = TerminalScreen(
    text: "$ go test ./...\nok  api/internal/users\n\n   \n", isAlternate: false,
    isAtPrompt: false)

  private func row(
    title: String = "zsh", report: PaneAttentionItem? = nil, screen: TerminalScreen?,
    outage: String? = nil
  ) -> PanePopupRow {
    PanePopupRow(
      title: title, outage: outage, report: report, screen: screen, folder: "~/code/api")
  }

  @Test
  func aReportNamesTheRowAndBeatsTheTerminalsText() {
    let report = PaneAttentionItem(
      level: .needsYou, app: "claude", message: "Run go test?", updatedAt: 1)
    let asking = row(report: report, screen: screen)
    #expect(asking.name == "claude")
    #expect(asking.line == "Run go test?")
    #expect(asking.needsYou)

    let offline = row(report: report, screen: screen, outage: "Linked server offline.")
    #expect(offline.line == "Linked server offline.")
    #expect(!offline.needsYou)

    let silent = row(report: PaneAttentionItem(level: .working, updatedAt: 1), screen: screen)
    #expect(silent.name == "zsh")
    #expect(silent.line == "ok  api/internal/users")
    #expect(!silent.needsYou)
  }

  @Test
  func withoutAReportTheLineIsTheLastRowOrTheFolder() {
    #expect(row(screen: screen).line == "ok  api/internal/users")
    let fullScreen = TerminalScreen(text: "q quit", isAlternate: true, isAtPrompt: false)
    #expect(row(screen: fullScreen).line == "~/code/api")
    let idle = TerminalScreen(text: "ok\n└─$", isAlternate: false, isAtPrompt: true)
    #expect(row(screen: idle).line == "~/code/api")
    #expect(row(title: "~/code/api", screen: idle).line == "")
    #expect(row(screen: nil).line == "")
  }

  @Test
  func theRowKeepsTheNearestCornerAndOpensTheSameWay() {
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
    for (popup, row) in [
      (CGRect(x: 600, y: 20, width: 330, height: 200), CGPoint(x: 650, y: 20)),
      (CGRect(x: 600, y: 580, width: 330, height: 200), CGPoint(x: 650, y: 751)),
      (CGRect(x: 30, y: 20, width: 600, height: 200), CGPoint(x: 30, y: 20)),
      // Narrower than the row.
      (CGRect(x: 790, y: 20, width: 190, height: 200), CGPoint(x: 700, y: 20)),
    ] {
      let frame = PanePopupRow.frame(from: popup, in: visible)
      #expect(frame == CGRect(origin: row, size: CGSize(width: 280, height: 29)))
      #expect(PanePopupRow.openFrame(fromRow: frame, size: popup.size, in: visible) == popup)
    }

    // A row dragged partly off the screen opens on it.
    let size = CGSize(width: 330, height: 200)
    let outside = CGRect(x: 900, y: -10, width: 280, height: 29)
    #expect(
      PanePopupRow.openFrame(fromRow: outside, size: size, in: visible)
        == CGRect(x: 670, y: 0, width: 330, height: 200))

    // One taller than the screen keeps its header on it.
    let low = CGRect(x: 650, y: 20, width: 280, height: 29)
    #expect(
      PanePopupRow.openFrame(fromRow: low, size: CGSize(width: 330, height: 900), in: visible).maxY
        == 800)
  }
}
