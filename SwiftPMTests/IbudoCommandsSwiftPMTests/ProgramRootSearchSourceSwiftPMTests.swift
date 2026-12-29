import IbudoCommands
import IbudoCore
import Testing

struct ProgramRootSearchSourceSwiftPMTests {
  @Test
  func subtitleNamesTheFolderOnlyWhenTheProgramHasOne() {
    let rows = ProgramRootSearchSource(programs: [
      TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit"),
      TerminalProgram(id: "dev", name: "Dev server", command: "pnpm dev", folder: "~/site"),
    ]).rows(context: .empty)

    #expect(rows.map(\.subtitle) == ["lazygit", "pnpm dev · ~/site"])
  }

  @Test
  func theRowShowsTheKeysThatOpenTheProgramAsItIsSetUp() {
    let keys = ShortcutDisplay(trigger: .shortcut(Shortcut("cmd-l")), leader: nil)
    let rows = ProgramRootSearchSource(
      programs: [TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit")],
      shortcut: { request in
        request == ActionRequest(id: "program.open", payload: ["program": .string("lazygit")])
          ? keys : nil
      }
    ).rows(context: .empty)

    #expect(rows.map(\.shortcut) == [keys])
  }

  @Test
  func editRefusalLeavesOpeningAvailable() throws {
    let row = try #require(
      ProgramRootSearchSource(
        programs: [TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit")],
        editRefusal: ActionUnavailable(reason: "Edited elsewhere.", diagnosticCode: "x")
      ).rows(context: .empty).first)
    let edit = try #require(row.secondaryActions.first { $0.actionID == "program.edit" })

    #expect(!edit.enabled)
    #expect(edit.unavailableReason == "Edited elsewhere.")
    #expect(row.primaryAction.enabled)
  }
}
