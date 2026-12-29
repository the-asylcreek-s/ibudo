import Foundation
import IbudoCore

public struct ProgramRootSearchSource: Sendable {
  private let programs: [TerminalProgram]
  private let editRefusal: ActionUnavailable?
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  /// `availability` decides the places a program can open in right now.
  public init(
    programs: [TerminalProgram], editRefusal: ActionUnavailable? = nil,
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.programs = programs
    self.editRefusal = editRefusal
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    programs.map { program in
      func open(_ title: String, in place: TerminalProgram.Place? = nil) -> RootSearchAction {
        var payload: [String: ActionPayload] = ["program": .string(program.id)]
        if let place { payload["place"] = .string(place.rawValue) }
        return RootSearchAction(
          title: title, actionID: "program.open", payload: payload,
          availability: availability(
            ActionRequest(id: "program.open", payload: payload), context.capturedActionContext))
      }
      return RootSearchRow(
        id: "program:\(program.id)",
        kind: .program,
        title: program.name,
        subtitle: [program.command, program.folder].compactMap { $0 }.joined(separator: " · "),
        category: "Programs",
        typeLabel: RootSearchResultKind.program.typeLabel,
        actionID: nil,
        primaryAction: open("Open"),
        secondaryActions: [
          open("New Pane", in: .pane),
          open("Split Right", in: .splitRight),
          open("Split Down", in: .splitDown),
          open("New Tab", in: .tab),
          open("Floating Pane", in: .floating),
          RootSearchAction(
            title: "Edit…", actionID: "program.edit", payload: ["program": .string(program.id)],
            refusal: editRefusal),
        ]
      )
    }
  }
}
