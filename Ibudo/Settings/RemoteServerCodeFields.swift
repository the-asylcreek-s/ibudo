import IbudoAppShell
import IbudoCore
import SwiftUI

struct RemoteServerCodeFields: View {
  @Binding var address: String
  @Binding var code: String
  @Binding var name: String
  @State private var codeSelection: TextSelection?

  var body: some View {
    Grid(
      alignment: .leading, horizontalSpacing: IbudoTheme.scaled(12),
      verticalSpacing: IbudoTheme.scaled(9)
    ) {
      row("Address") {
        TextField("Address", text: $address, prompt: Text(verbatim: ""))
          .autocorrectionDisabled()
          .accessibilityIdentifier("servers.add.address")
      }
      row("Code") {
        TextField("Code", text: $code, selection: $codeSelection, prompt: Text(verbatim: ""))
          .autocorrectionDisabled()
          .accessibilityIdentifier("servers.add.code")
      }
      row("Name") {
        TextField(
          "Name", text: $name,
          prompt: Text("Hostname of the other Mac").foregroundStyle(IbudoTheme.tertiaryText)
        )
        .accessibilityIdentifier("servers.add.name")
      }
    }
    .onChange(of: address) { _, typed in fill(from: typed) }
    .onChange(of: code) { _, typed in
      if !fill(from: typed) { group(typed) }
    }
  }

  private func row(_ title: String, @ViewBuilder field: () -> some View) -> some View {
    GridRow {
      Text(title).foregroundStyle(IbudoTheme.secondaryText).accessibilityHidden(true)
      field().settingsField()
    }
  }

  /// A pasted link fills both fields, whichever it was pasted into.
  @discardableResult private func fill(from text: String) -> Bool {
    guard let link = PairingLink(text) else { return false }
    address = link.address
    codeSelection = nil
    code = PairingCode.grouped(link.code)
    return true
  }

  private func group(_ typed: String) {
    var caret = typed.count
    // The selection can still be the one from before this edit, with an index past the new end.
    // Measuring to it traps.
    if case .selection(let range)? = codeSelection?.indices, range.lowerBound <= typed.endIndex {
      caret = typed.distance(from: typed.startIndex, to: range.lowerBound)
    }
    let grouped = PairingCode.regrouped(typed, caret: caret)
    guard grouped.text != typed else { return }
    code = grouped.text
    // `limitedBy:` because a pasted combining mark can join the dash put before it, which leaves
    // fewer characters than were counted.
    let end = grouped.text.endIndex
    codeSelection = TextSelection(
      insertionPoint: grouped.text.index(
        grouped.text.startIndex, offsetBy: grouped.caret, limitedBy: end) ?? end)
  }
}
