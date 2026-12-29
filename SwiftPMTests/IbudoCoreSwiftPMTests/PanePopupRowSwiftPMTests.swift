import CoreGraphics
import IbudoCore
import Testing

struct PanePopupRowSwiftPMTests {
  private let screen = TerminalScreen(
    text: "$ go test ./...\nok  api/internal/users\n\n   \n", isAlternate: false)

  private func row(
    report: PaneAttentionItem? = nil, screen: TerminalScreen?, outage: String? = nil
  ) -> PanePopupRow {
    PanePopupRow(
      title: "zsh", outage: outage, report: report, screen: screen, folder: "~/code/api")
  }

  @Test
  func aReportNamesTheRowAndBeatsTheTerminalsText() {
    let report = PaneAttentionItem(
      level: .needsYou, app: "claude", message: "Run go test?", updatedAt: 1)
    let asking = row(report: report, screen: screen)
    #expect(asking.name == "claude")
    #expect(asking.line == "Run go test?")
    #expect(asking.needsYou)

    let offline = row(report: report, screen: screen, outage: "Remote server offline.")
    #expect(offline.line == "Remote server offline.")
    #expect(!offline.needsYou)

    let silent = row(report: PaneAttentionItem(level: .working, updatedAt: 1), screen: screen)
    #expect(silent.name == "zsh")
    #expect(silent.line == "ok  api/internal/users")
    #expect(!silent.needsYou)
  }

  @Test
  func withoutAReportTheLineIsTheLastRowOrAFullScreenProgramsFolder() {
    #expect(row(screen: screen).line == "ok  api/internal/users")
    #expect(row(screen: TerminalScreen(text: "q quit", isAlternate: true)).line == "~/code/api")
    #expect(row(screen: nil).line == "")
  }

  @Test
  func theRowKeepsTheNearerScreenEdgeAndOpensTheSameWay() {
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let size = CGSize(width: 330, height: 200)

    let low = PanePopupRow.frame(from: CGRect(x: 600, y: 20, width: 330, height: 200), in: visible)
    #expect(low == CGRect(x: 600, y: 20, width: 330, height: 29))
    #expect(
      PanePopupRow.openFrame(fromRow: low, size: size, in: visible)
        == CGRect(x: 600, y: 20, width: 330, height: 200))

    let top = CGRect(x: 600, y: 580, width: 330, height: 200)
    let high = PanePopupRow.frame(from: top, in: visible)
    #expect(high == CGRect(x: 600, y: 751, width: 330, height: 29))
    #expect(PanePopupRow.openFrame(fromRow: high, size: size, in: visible) == top)

    // A row dragged partly off the screen opens on it.
    let outside = CGRect(x: 900, y: -10, width: 330, height: 29)
    #expect(
      PanePopupRow.openFrame(fromRow: outside, size: size, in: visible)
        == CGRect(x: 670, y: 0, width: 330, height: 200))

    // One taller than the screen keeps its header on it.
    #expect(
      PanePopupRow.openFrame(fromRow: low, size: CGSize(width: 330, height: 900), in: visible).maxY
        == 800)
  }
}
