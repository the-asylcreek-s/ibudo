import AppKit
import IbudoCore
import SwiftUI

public struct SSHRemoteCWDSetupGuideView: View {
  @State private var content: SSHRemoteCWDSetupGuideContent
  @State private var copiedValue: String?
  @State private var rollbackExpanded = false
  private let dismiss: () -> Void
  private let copyToPasteboard: (String) -> Bool

  public init(
    content: SSHRemoteCWDSetupGuideContent,
    dismiss: @escaping () -> Void,
    copyToPasteboard: @escaping (String) -> Bool = { value in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(value, forType: .string)
    }
  ) {
    _content = State(initialValue: content)
    self.dismiss = dismiss
    self.copyToPasteboard = copyToPasteboard
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      selectors
      ScrollView {
        VStack(spacing: 12) {
          serverCard
          shellCard
          reconnectCard
          rollbackCard
        }
        .padding(18)
      }
      footer
    }
    .frame(width: 620, height: 680)
    .background(AppChromeStyle.regionSunkenFill)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("Remote cwd setup")
        .font(AppChromeStyle.titleFont(size: 20))
      Text("Complete these steps on the remote machine, then reconnect the profile.")
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.secondaryText)
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(content.profile.displayName)
            .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
          Text(content.profile.endpoint)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      } icon: {
        Image(systemName: "lock.rectangle.stack")
          .foregroundStyle(IbudoTheme.accent)
      }
      .padding(.top, 5)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(20)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private var selectors: some View {
    HStack(spacing: 18) {
      setupPicker("Remote host", selection: $content.platform)
      setupPicker("Login shell", selection: $content.shell)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private func setupPicker<Value>(
    _ title: String,
    selection: Binding<Value>
  ) -> some View
  where
    Value: Hashable & CaseIterable & RawRepresentable,
    Value.RawValue == String
  {
    VStack(alignment: .leading, spacing: 5) {
      Text(title)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.secondaryText)
      Picker(title, selection: selection) {
        ForEach(Array(Value.allCases), id: \.self) { value in
          Text(value.rawValue).tag(value)
        }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .accessibilityLabel(title)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var serverCard: some View {
    setupCard(
      number: 1,
      title: "Update the SSH server",
      badge: "Administrator"
    ) {
      Text(content.serverEditInstruction)
        .guideExplanation()

      instructionLabel("File to edit")
      copyRow(content.serverConfigurationPath, label: "Copy SSH server configuration path")
      Text(content.serverSettingInstruction)
        .guideExplanation()
      instructionLabel("Add this line")
      copyRow(content.serverConfigurationLine, label: "Copy SSH server setting")

      if content.platform == .linux {
        Text(
          "Alternative: edit a file under /etc/ssh/sshd_config.d/ only when the main configuration already includes that directory."
        )
        .guideNote()
      }
    }
  }

  private var shellCard: some View {
    setupCard(
      number: 2,
      title: "Activate the \(content.shell.rawValue) hook",
      badge: "Your account"
    ) {
      Text(content.shellEditInstruction)
        .guideExplanation()

      instructionLabel(content.shell == .bash ? "Use the first existing file" : "File to edit")
      ForEach(content.shellStartupPaths, id: \.self) { path in
        copyRow(path, label: "Copy \(content.shell.rawValue) startup file path")
      }
      Text(content.shellSettingInstruction)
        .guideExplanation()
      instructionLabel("Add this line")
      copyRow(content.shellSourceLine, label: "Copy \(content.shell.rawValue) source line")

      Text(
        "Ibudo already installs this guarded integration file. If it is temporarily unavailable, shell startup continues normally."
      )
      .guideNote()
    }
  }

  private var reconnectCard: some View {
    setupCard(number: 3, title: "Validate, apply, and reconnect", badge: "Final step") {
      Text("On the remote host, validate the SSH server configuration before reloading it.")
        .guideExplanation()
      instructionLabel("Validate")
      copyRow(content.validationCommand, label: "Copy validation command")
      Text(content.applyGuidance)
        .guideExplanation()
      ForEach(content.reloadCommands, id: \.self) { command in
        copyRow(command, label: "Copy SSH service reload command")
      }
      if !content.reloadCommands.isEmpty {
        Text(
          "Use only the command for the service that exists. If the host does not use systemd, reload SSH with that operating system’s service manager."
        )
        .guideNote()
      }
      Text(
        "Keep the current connection open until a new login succeeds. Then open a new Ibudo SSH pane; existing panes retain their launch environment."
      )
      .guideNote()
      Label(
        "After reconnecting, changing directory at a prompt should update the focused pane’s remote cwd.",
        systemImage: "checkmark.circle"
      )
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .padding(.top, 3)
    }
  }

  private var rollbackCard: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeInOut(duration: 0.15)) {
          rollbackExpanded.toggle()
        }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: rollbackExpanded ? "chevron.down" : "chevron.right")
            .frame(width: 12)
          Text("Rollback")
          Spacer()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Rollback instructions")
      .accessibilityValue(rollbackExpanded ? "Expanded" : "Collapsed")

      if rollbackExpanded {
        Text(content.rollbackGuidance)
          .guideExplanation()
          .padding(.top, 10)
      }
    }
    .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
    .padding(14)
    .background(stepBackground)
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .stroke(IbudoTheme.accent.opacity(0.14), lineWidth: 1)
    }
  }

  private func setupCard<Content: View>(
    number: Int,
    title: String,
    badge: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 9) {
        Text(String(number))
          .font(AppChromeStyle.labelFont(size: 10, weight: .bold))
          .foregroundStyle(IbudoTheme.accent)
          .frame(width: 23, height: 23)
          .background(IbudoTheme.accent.opacity(0.14))
          .clipShape(RoundedRectangle(cornerRadius: 7))
        Text(title)
          .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
        Spacer(minLength: 8)
        Text(badge)
          .font(AppChromeStyle.bodyFont(size: 9))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .padding(.horizontal, 7)
          .padding(.vertical, 4)
          .background(AppChromeStyle.disabledControlFill)
          .clipShape(Capsule())
      }
      content()
    }
    .padding(14)
    .background(stepBackground)
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .stroke(IbudoTheme.accent.opacity(0.14), lineWidth: 1)
    }
  }

  private var stepBackground: Color {
    IbudoTheme.accent.opacity(0.08)
  }

  private func instructionLabel(_ value: String) -> some View {
    Text(value.uppercased())
      .font(AppChromeStyle.labelFont(size: 9, weight: .semibold))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .padding(.top, 2)
  }

  private func copyRow(_ value: String, label: String) -> some View {
    HStack(spacing: 8) {
      Text(value)
        .font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        if copyToPasteboard(value) { copiedValue = value }
      } label: {
        Image(systemName: copiedValue == value ? "checkmark" : "doc.on.doc")
      }
      .buttonStyle(.borderless)
      .help(label)
      .accessibilityLabel(label)
    }
    .padding(10)
    .background(AppChromeStyle.regionSunkenFill)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private var footer: some View {
    HStack {
      Spacer()
      Button("Done", action: dismiss)
        .keyboardShortcut(.defaultAction)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
    .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
  }
}

extension View {
  fileprivate func guideExplanation() -> some View {
    font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .fixedSize(horizontal: false, vertical: true)
  }

  fileprivate func guideNote() -> some View {
    font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.tertiaryText)
      .fixedSize(horizontal: false, vertical: true)
  }
}
