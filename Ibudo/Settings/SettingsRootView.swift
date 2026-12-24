import AppKit
import IbudoAppShell
import IbudoStorage
import Observation
import SwiftUI

struct SettingsRootView: View {
  let configuration: AppConfigurationOwner
  @Bindable var navigation: SettingsNavigationModel
  let remoteServers: RemoteServersRuntime?

  private var matches: [ConfigurationSetting] {
    ConfigurationSetting.allCases.filter {
      "\($0.label) \($0.help) \($0.rawValue)".localizedCaseInsensitiveContains(navigation.search)
    }
  }

  var body: some View {
    ScrollViewReader { proxy in
      Form {
        if configuration.operationError != nil || configuration.terminalApplicationError != nil {
          Section("Needs attention") {
            if let error = configuration.operationError {
              Text(error).foregroundStyle(IbudoTheme.error).textSelection(.enabled)
            }
            if let error = configuration.terminalApplicationError {
              Text(error).foregroundStyle(IbudoTheme.error).textSelection(.enabled)
            }
          }
        }
        if !navigation.search.isEmpty {
          searchResults
        } else if navigation.category == SettingsNavigationModel.filesCategory {
          SettingsFilesView(configuration: configuration)
        } else if navigation.category == SettingsNavigationModel.serversCategory,
          let remoteServers
        {
          ServersSettingsView(runtime: remoteServers, showsAddServer: $navigation.showsAddServer)
        } else {
          settingsControls
        }
      }
      .formStyle(.grouped)
      .font(IbudoTheme.swiftUIFont(size: 13))
      .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
      .sheet(isPresented: $navigation.showsAddServer) {
        if let remoteServers { AddRemoteServerSheet(runtime: remoteServers) }
      }
      .onChange(of: navigation.revealedSetting) { _, setting in
        if let setting { proxy.scrollTo(setting, anchor: .center) }
      }
      .onChange(of: navigation.revealsThemes) { _, reveals in
        if reveals { proxy.scrollTo(SettingsNavigationModel.themesAnchor, anchor: .top) }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// The theme list is not a `ConfigurationSetting`, so search knows it by these words.
  private static let themeSearchWords =
    "theme colour color dark light ghostty open vsx installed palette"

  private var matchesTheme: Bool {
    Self.themeSearchWords.localizedCaseInsensitiveContains(navigation.search)
  }

  @ViewBuilder private var searchResults: some View {
    if matches.isEmpty && !matchesTheme {
      Section { Text("No settings match your search.").foregroundStyle(IbudoTheme.secondaryText) }
    }
    ForEach(ConfigurationSettingCategory.allCases, id: \.rawValue) { category in
      let settings = matches.filter { $0.category == category }
      let showsTheme = category == .appearance && matchesTheme
      if !settings.isEmpty || showsTheme {
        Section(category.rawValue) {
          if showsTheme {
            Button {
              navigation.revealThemes()
            } label: {
              LabeledContent {
                Image(systemName: "chevron.forward").foregroundStyle(IbudoTheme.tertiaryText)
              } label: {
                VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
                  Text("Theme")
                  Text(SettingsNavigationModel.themesAnchor).font(IbudoTheme.swiftUIFont(size: 11))
                    .foregroundStyle(IbudoTheme.secondaryText)
                }
              }.contentShape(Rectangle())
                .padding(.vertical, IbudoTheme.scaledExtra(4))
            }.buttonStyle(.plain)
          }
          ForEach(settings) { setting in
            Button {
              navigation.reveal(setting)
            } label: {
              LabeledContent {
                Image(systemName: "chevron.forward").foregroundStyle(IbudoTheme.tertiaryText)
              } label: {
                VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
                  Text(setting.label)
                  Text(setting.rawValue).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(
                    IbudoTheme.secondaryText)
                }
              }.contentShape(Rectangle())
                .padding(.vertical, IbudoTheme.scaledExtra(4))
            }.buttonStyle(.plain)
          }
        }
      }
    }
  }

  @ViewBuilder private var settingsControls: some View {
    switch navigation.category {
    case ConfigurationSettingCategory.appearance.rawValue:
      AppearanceSettingsView(configuration: configuration, navigation: navigation)
    case ConfigurationSettingCategory.terminal.rawValue:
      settingsSection("Ghostty", settings: [.ghosttyConfigPath, .ghosttyReadUserConfig])
      settingsSection(
        "Terminal overrides", settings: [.shellIntegration],
        footer:
          "Changes reload open terminals, including SSH and forwarded ones. Shell integration cannot rerun shell startup scripts."
      )
      settingsSection("Behavior", settings: [.lastPaneExit, .newPanePosition, .newTabPosition])
      settingsSection(
        "Tool detection", settings: [.nvimDiscovery, .tmuxDiscovery],
        footer: "Changes apply to terminals you open afterwards.")
    case ConfigurationSettingCategory.browser.rawValue:
      settingsSection(
        "Browser", settings: [.searchEngine, .pullRequestDestination, .terminalLinkDestination])
    case ConfigurationSettingCategory.filesAndGit.rawValue:
      settingsSection(
        "Files panel", settings: [.showDotfiles, .showNoise, .noise],
        footer:
          "Show dotfiles and Show noise apply to workspace tabs you open afterwards; the buttons in the panel still switch them for the current tab. Noise names apply right away."
      )
      settingsSection("File preview", settings: [.previewWrapLines, .previewMarkdown])
      settingsSection("Git panel", settings: [.showAuthorPhotos])
    case ConfigurationSettingCategory.notifications.rawValue:
      settingsSection(
        "Notifications", settings: [.notificationsEnabled, .notificationSound, .dockBadge])
    case ConfigurationSettingCategory.shortcuts.rawValue:
      settingsSection("Leader shortcut", settings: [.leader, .leaderTimeout])
      settingsSection("Command palette", settings: [.paletteNumberHintDelay])
      SettingsSourceFileView(configuration: configuration, file: .keymap)
    case ConfigurationSettingCategory.startupAndStorage.rawValue:
      settingsSection("Startup", settings: [.restoreOnStartup])
      if let updater = AppUpdater.shared { UpdatesSettingsView(updater: updater) }
      settingsSection("Storage", settings: [.githubCacheTTL, .runtimeLogRetention])
      settingsSection("Downloads", settings: [.downloadsDirectory])
    default:
      EmptyView()
    }
  }

  private func settingsSection(
    _ title: String, settings: [ConfigurationSetting], footer: String? = nil
  )
    -> some View
  {
    SettingsSection(
      title: title, settings: settings, footer: footer, configuration: configuration,
      navigation: navigation)
  }
}

private struct SettingsFilesView: View {
  let configuration: AppConfigurationOwner
  var body: some View {
    Group {
      SettingsSourceFileView(configuration: configuration, file: .config)
      SettingsSourceFileView(configuration: configuration, file: .keymap)
      Section {
        LabeledContent("Config", value: configuration.current.configState.rawValue)
        LabeledContent("Keymap", value: configuration.current.keymapState.rawValue)
      } header: {
        Text("Current load status")
      } footer: {
        Text(
          "Missing sources use defaults. Invalid sources retain the previous valid values, or startup defaults."
        )
      }
      Section("Diagnostics") {
        if configuration.current.diagnostics.isEmpty {
          Text("No current source diagnostics.").foregroundStyle(IbudoTheme.secondaryText)
        }
        ForEach(Array(configuration.current.diagnostics.prefix(100).enumerated()), id: \.offset) {
          _, diagnostic in
          VStack(alignment: .leading, spacing: 3) {
            Text("\(diagnostic.domain.rawValue) · \(diagnostic.severity.rawValue)").font(
              IbudoTheme.swiftUIFont(size: 11, weight: .bold))
            Text(String(diagnostic.summary.prefix(2000)))
            if let location = diagnostic.location {
              Text(location).font(IbudoTheme.swiftUIFont(size: 11))
            }
            Text(
              "Recovery: \(diagnostic.recovery.rawValue). Open the source, correct it, then Reload Files."
            )
            .font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
          }.textSelection(.enabled)
        }
      }
      if !configuration.current.unknownKeys.isEmpty {
        Section {
          ForEach(Array(configuration.current.unknownKeys.enumerated()), id: \.offset) { _, key in
            Text(key).textSelection(.enabled)
          }
        } header: {
          Text("Unknown keys")
        } footer: {
          Text(
            "ibùdó doesn't use these keys in config.toml. Check the spelling, or remove them.")
        }
      }
      if let summary = configuration.terminalSummary {
        Section("Last terminal reload") {
          LabeledContent("Applied", value: String(summary.appliedCount))
          LabeledContent("Unchanged", value: String(summary.unchangedCount))
          LabeledContent("Skipped", value: String(summary.skippedCount))
          LabeledContent("Failed", value: String(summary.failedCount))
        }
      }
    }
  }
}

struct SettingsSourceFileView: View {
  let configuration: AppConfigurationOwner
  let file: ConfigurationTemplateFile
  private var url: URL {
    file == .config ? configuration.current.paths.configURL : configuration.current.paths.keymapURL
  }
  // Known editors are listed explicitly; Launch Services also offers browsers and Notes for text.
  private static let editorBundleIDs = [
    "dev.zed.Zed", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.sublimetext.4",
    "com.barebones.bbedit", "com.panic.Nova", "com.apple.dt.Xcode", "com.apple.TextEdit",
  ]
  private var installedEditors: [URL] {
    Self.editorBundleIDs.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
  }
  var body: some View {
    Section {
      LabeledContent {
        HStack(spacing: 4) {
          Button {
            if !NSWorkspace.shared.open(url) { configuration.reportOpenFailure() }
          } label: {
            Text(file == .config ? "Open Config" : "Open Keymap")
              .font(IbudoTheme.swiftUIFont(size: 13))
          }
          IbudoMenuButton(items: {
            installedEditors.map { app in
              .action(title: FileManager.default.displayName(atPath: app.path)) {
                open(with: app)
              }
            }
              + [.separator, .action(title: "Choose Application…", action: chooseApplication)]
          }) {
            Image(systemName: "chevron.down")
              .font(IbudoTheme.iconFont(size: 10, weight: .semibold))
              .frame(width: 22, height: 22)
          }
          .accessibilityLabel("Open with another application")
        }
        .fixedSize()
      } label: {
        Text(url.path).font(IbudoTheme.swiftUIFont(size: 12)).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      LabeledContent("Default template") {
        Button {
          Task { await configuration.createDefault(file) }
        } label: {
          Text("Create Default File").font(IbudoTheme.swiftUIFont(size: 13))
        }
      }
    } header: {
      Text(file == .config ? "Config source" : "Keymap source")
    } footer: {
      Text(
        file == .config
          ? "Create only if missing; existing files are never replaced."
          : "Bindings apply when you save the file. Create only if missing; existing files are never replaced."
      )
    }
  }

  private func open(with app: URL) {
    Task {
      do {
        try await NSWorkspace.shared.open(
          [url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
      } catch {
        configuration.reportOpenFailure()
      }
    }
  }

  private func chooseApplication() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.prompt = "Open"
    if panel.runModal() == .OK, let app = panel.url { open(with: app) }
  }
}
