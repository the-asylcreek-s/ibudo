import IbudoCore
import SwiftUI

public struct SSHImportPreviewView: View {
  public static let configNote =
    "Imported hosts use your `~/.ssh/config`. To import hosts from another file, add `Include <file>` to `~/.ssh/config`."

  /// The chrome font is already monospaced, so code spans get a chip instead.
  @MainActor private static var configNoteText: AttributedString {
    var text = (try? AttributedString(markdown: configNote)) ?? AttributedString(configNote)
    let codeRanges = text.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
    for range in codeRanges {
      text[range].foregroundColor = IbudoTheme.primaryText
      text[range].backgroundColor = AppChromeStyle.chipFill
    }
    return text
  }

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

      HStack(alignment: .firstTextBaseline, spacing: 24) {
        Text(Self.configNoteText)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText)
          .frame(maxWidth: 380, alignment: .leading)
        Spacer(minLength: 0)
        Text("\(state.selectedCount) selected")
          .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
          .foregroundStyle(IbudoTheme.primaryText)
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
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.groups(state.preview?.aliases ?? []), id: \.sourceFile) { group in
              fileGroup(group)
            }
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

  private struct FileGroup {
    let sourceFile: String
    let aliases: [SSHImportAlias]
  }

  /// Groups keep the order OpenSSH reads the files in.
  private static func groups(_ aliases: [SSHImportAlias]) -> [FileGroup] {
    var order: [String] = []
    var byFile: [String: [SSHImportAlias]] = [:]
    for alias in aliases {
      if byFile[alias.sourceFile] == nil { order.append(alias.sourceFile) }
      byFile[alias.sourceFile, default: []].append(alias)
    }
    return order.map { FileGroup(sourceFile: $0, aliases: byFile[$0] ?? []) }
  }

  private func fileGroup(_ group: FileGroup) -> some View {
    let imported = group.aliases.filter(\.alreadyImported).count
    let hosts = group.aliases.count == 1 ? "1 host" : "\(group.aliases.count) hosts"
    return VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        Text((group.sourceFile as NSString).abbreviatingWithTildeInPath)
          .foregroundStyle(IbudoTheme.primaryText)
          .lineLimit(1)
          .truncationMode(.head)
          .padding(.horizontal, 6)
          .padding(.vertical, 1)
          .background(AppChromeStyle.chipFill, in: RoundedRectangle(cornerRadius: 5))
        Spacer(minLength: 12)
        Text(imported == 0 ? hosts : "\(hosts) · \(imported) imported")
          .foregroundStyle(IbudoTheme.secondaryText)
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .padding(.horizontal, 4)

      VStack(spacing: 0) {
        ForEach(Array(group.aliases.enumerated()), id: \.offset) { index, alias in
          aliasRow(alias)
            .overlay(alignment: .top) {
              if index > 0 { SeparatorLine(axis: .horizontal) }
            }
        }
      }
      .background(AppChromeStyle.regionSunkenFill, in: RoundedRectangle(cornerRadius: 10))
      .clipShape(RoundedRectangle(cornerRadius: 10))
    }
  }

  private func aliasRow(_ alias: SSHImportAlias) -> some View {
    HStack(spacing: 10) {
      Toggle(
        isOn: Binding(
          get: { state.selectedAliases.contains(alias.alias) },
          set: { state.setSelected(alias.alias, $0) }
        )
      ) {
        Text(alias.alias)
          .foregroundStyle(alias.alreadyImported ? IbudoTheme.secondaryText : IbudoTheme.foreground)
          .lineLimit(1)
      }
      .disabled(alias.alreadyImported)
      Spacer(minLength: 8)
      if alias.alreadyImported {
        Text("Imported")
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(IbudoTheme.secondaryText)
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(AppChromeStyle.chipFill, in: Capsule())
      }
      Text(":\(alias.line)")
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.tertiaryText)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }
}
