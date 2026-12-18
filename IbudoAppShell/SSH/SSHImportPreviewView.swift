import IbudoCore
import SwiftUI

public struct SSHImportPreviewView: View {
  public static let configNote =
    "Imported hosts use your `~/.ssh/config`. To import hosts from another file, add `Include <file>` to `~/.ssh/config`."

  @Bindable private var state: SSHImportPreviewState
  private let cancel: () -> Void
  private let confirm: SSHImportConfirmation

  public init(
    state: SSHImportPreviewState,
    cancel: @escaping () -> Void,
    confirm: @escaping SSHImportConfirmation
  ) {
    self.state = state
    self.cancel = cancel
    self.confirm = confirm
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Import SSH Hosts")
        .font(AppChromeStyle.titleFont(size: 14))

      HStack {
        Text(LocalizedStringKey(Self.configNote))  // renders the backticked paths as code
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText)
        Spacer()
        Text("\(state.selectedCount) selected")
          .foregroundStyle(IbudoTheme.secondaryText)
      }

      if let rootFailureMessage = state.rootFailureMessage {
        ThemedUnavailableView(
          "Import Preview Unavailable",
          systemImage: "exclamationmark.triangle",
          description: rootFailureMessage
        )
      } else if state.preview?.aliases.isEmpty != false {
        ThemedUnavailableView(
          "No SSH Hosts Found",
          systemImage: "network",
          description: "Your ~/.ssh/config declares no importable hosts."
        )
      } else {
        List {
          ForEach(Array((state.preview?.aliases ?? []).enumerated()), id: \.offset) { _, alias in
            aliasRow(alias)
          }
        }
      }

      if let failure = state.confirmationFailureMessage {
        Text(failure)
          .foregroundStyle(IbudoTheme.error)
          .lineLimit(3)
      }

      HStack {
        Spacer()
        Button(action: cancel) { Text("Cancel").font(AppChromeStyle.bodyFont(size: 12)) }
          .disabled(state.isConfirming)
        Button {
          Task { await state.confirm(using: confirm) }
        } label: {
          Text(state.isConfirming ? "Importing…" : "Import").font(AppChromeStyle.bodyFont(size: 12))
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!state.canConfirm || state.selectedCount == 0)
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(20)
    .frame(width: 620, height: 520)
    .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
  }

  private func aliasRow(_ alias: SSHImportAlias) -> some View {
    Toggle(
      isOn: Binding(
        get: { state.selectedAliases.contains(alias.alias) },
        set: { state.setSelected(alias.alias, $0) }
      )
    ) {
      VStack(alignment: .leading, spacing: 2) {
        Text(alias.alias)
        Text("\(alias.sourceFile):\(alias.line)")
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText)
          .lineLimit(1)
          .truncationMode(.head)
        if alias.alreadyImported {
          Text("Already imported")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(IbudoTheme.secondaryText)
        }
      }
    }
    .disabled(alias.alreadyImported)
  }
}
