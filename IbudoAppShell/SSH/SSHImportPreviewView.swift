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
            Text("Shows each Host block's own settings. Host * and Match blocks still apply when ssh connects.")
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(IbudoTheme.tertiaryText)
              .padding(.horizontal, 4)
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
        columnHeader
        ForEach(Array(group.aliases.enumerated()), id: \.offset) { _, alias in
          aliasRow(alias)
            .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
        }
      }
      .background(AppChromeStyle.regionSunkenFill, in: RoundedRectangle(cornerRadius: 10))
      .clipShape(RoundedRectangle(cornerRadius: 10))
    }
  }

  private enum Column {
    static let checkbox: CGFloat = 16
    static let alias: CGFloat = 120
    static let key: CGFloat = 120
    static let line: CGFloat = 36
  }

  private var columnHeader: some View {
    HStack(spacing: 10) {
      Color.clear.frame(width: Column.checkbox, height: 1)
      Text("ALIAS").frame(width: Column.alias, alignment: .leading)
      Text("DESTINATION").frame(maxWidth: .infinity, alignment: .leading)
      Text("KEY / VIA").frame(width: Column.key, alignment: .leading)
      Text("LINE").frame(width: Column.line, alignment: .trailing)
    }
    .font(AppChromeStyle.bodyFont(size: 10))
    .foregroundStyle(IbudoTheme.tertiaryText)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }

  private func aliasRow(_ alias: SSHImportAlias) -> some View {
    let isSelected = Binding(
      get: { state.selectedAliases.contains(alias.alias) },
      set: { state.setSelected(alias.alias, $0) }
    )
    let destination = Self.destination(alias)
    let keyOrJump = Self.keyOrJump(alias)
    return HStack(spacing: 10) {
      Group {
        if alias.alreadyImported {
          // Mixed sources draw the dash checkbox, which marks the host as already imported.
          Toggle(sources: [Binding.constant(true), .constant(false)], isOn: \.self) { Text(alias.alias) }
            .disabled(true)
            .help("Already imported")
            .accessibilityValue("Imported")
        } else {
          Toggle(isOn: isSelected) { Text(alias.alias) }
        }
      }
      .labelsHidden()
      .frame(width: Column.checkbox)
      .pointerStyle(alias.alreadyImported ? .operationNotAllowed : nil)
      Text(alias.alias)
        .foregroundStyle(alias.alreadyImported ? IbudoTheme.secondaryText : IbudoTheme.foreground)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: Column.alias, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if !alias.alreadyImported { isSelected.wrappedValue.toggle() } }
      Text(destination ?? "—")
        .foregroundStyle(destination == nil ? IbudoTheme.tertiaryText : IbudoTheme.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(keyOrJump ?? "—")
        .foregroundStyle(keyOrJump == nil ? IbudoTheme.tertiaryText : IbudoTheme.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: Column.key, alignment: .leading)
      Text(":\(alias.line)")
        .foregroundStyle(IbudoTheme.tertiaryText)
        .frame(width: Column.line, alignment: .trailing)
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  /// `user@host:port` from the alias's own Host block, or nil when it sets none of them.
  private static func destination(_ alias: SSHImportAlias) -> String? {
    guard alias.hostName != nil || alias.user != nil || alias.port != nil else { return nil }
    let user = alias.user.map { "\($0)@" } ?? ""
    let port = alias.port.map { ":\($0)" } ?? ""
    return user + (alias.hostName ?? alias.alias) + port
  }

  private static func keyOrJump(_ alias: SSHImportAlias) -> String? {
    // `none` turns either setting off.
    func value(_ setting: String?) -> String? {
      setting?.caseInsensitiveCompare("none") == .orderedSame ? nil : setting
    }
    if let jump = value(alias.proxyJump) { return "via \(jump)" }
    return value(alias.identityFile).map { ($0 as NSString).lastPathComponent }
  }
}
