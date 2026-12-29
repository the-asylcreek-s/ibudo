import AppKit
import IbudoAppShell
import IbudoCore
import IbudoStorage
import Observation
import SwiftUI

struct SettingsRootView: View {
  let configuration: AppConfigurationOwner
  @Bindable var navigation: SettingsNavigationModel
  let remoteServers: RemoteServersRuntime?
  /// Without it the Keybindings page has no list, and the Programs page shows no keys.
  var routing: CommandRoutingRuntime?

  /// Set while the Keybindings page shows its list, which is not part of the grouped form.
  private var listRouting: CommandRoutingRuntime? {
    navigation.search.isEmpty
      && navigation.category == ConfigurationSettingCategory.keybindings.rawValue ? routing : nil
  }

  private var editor: KeybindingsEditor {
    navigation.keybindingsEditor(configuration: configuration, routing: routing)
  }

  private var showsProgramKeys: Bool {
    routing != nil && navigation.search.isEmpty
      && navigation.category == SettingsNavigationModel.programsCategory
  }

  private var matches: [ConfigurationSetting] {
    ConfigurationSetting.allCases.filter {
      "\($0.label) \($0.help) \($0.rawValue)".localizedCaseInsensitiveContains(navigation.search)
    }
  }

  var body: some View {
    ScrollViewReader { proxy in
      VStack(spacing: 0) {
        if let listRouting { keybindingList(listRouting) } else { pageForm }
      }
      .background { if listRouting != nil { SettingsPageBackground().ignoresSafeArea() } }
      .font(IbudoTheme.swiftUIFont(size: 13))
      .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
      .sheet(isPresented: $navigation.showsAddServer) {
        if let remoteServers { AddRemoteServerSheet(runtime: remoteServers) }
      }
      .onChange(of: configuration.revision) { _, _ in
        navigation.programsReloaded(configuration.current.config.terminal.programs)
      }
      .onChange(of: routing?.shortcutRevision.value) { _, _ in
        navigation.keybindingsEditor?.keymapChanged()
      }
      .onChange(of: configuration.isNotLoaded(.keymap)) { _, isBroken in
        if isBroken { navigation.keybindingsEditor?.cancel() }
      }
      .onChange(of: navigation.revealedSetting) { _, setting in
        if let setting { proxy.scrollTo(setting, anchor: .center) }
      }
      .onChange(of: navigation.revealsThemes) { _, reveals in
        if reveals { proxy.scrollTo(SettingsNavigationModel.themesAnchor, anchor: .top) }
      }
      .onChange(of: navigation.programDraft.map(ObjectIdentifier.init)) { _, openRow in
        if let openRow { proxy.scrollTo(openRow) }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var pageForm: some View {
    Form {
      attentionSection
      if !navigation.search.isEmpty {
        searchResults
      } else if navigation.category == SettingsNavigationModel.filesCategory {
        SettingsFilesView(configuration: configuration)
      } else if navigation.category == SettingsNavigationModel.programsCategory {
        ProgramsSettingsView(
          configuration: configuration, navigation: navigation,
          editor: routing == nil ? nil : editor)
      } else if navigation.category == SettingsNavigationModel.serversCategory,
        let remoteServers
      {
        ServersSettingsView(runtime: remoteServers, showsAddServer: $navigation.showsAddServer)
      } else {
        settingsControls
      }
    }
    .formStyle(.grouped)
  }

  @ViewBuilder private func keybindingList(_ routing: CommandRoutingRuntime) -> some View {
    if needsAttention { StaticSettingsForm { attentionSection } }
    KeybindingsSettingsView(routing: routing, navigation: navigation, editor: editor) {
      keymapSettings
    }
  }

  private var needsAttention: Bool {
    configuration.operationError != nil || configuration.terminalApplicationError != nil
      || keymapProblem != nil
  }

  /// Why the controls that change keybindings are off.
  private var keymapProblem: String? {
    (listRouting != nil || showsProgramKeys) && configuration.isNotLoaded(.keymap)
      ? "The keymap file has a mistake. Fix it to change keybindings here." : nil
  }

  @ViewBuilder private var attentionSection: some View {
    if needsAttention {
      Section {
        if let error = configuration.operationError {
          Text(error).foregroundStyle(IbudoTheme.error).textSelection(.enabled)
        }
        if let error = configuration.terminalApplicationError {
          Text(error).foregroundStyle(IbudoTheme.error).textSelection(.enabled)
        }
        if let keymapProblem { Text(keymapProblem).foregroundStyle(IbudoTheme.error) }
      } header: {
        SettingsSectionHeader("Needs attention")
      }
    }
  }

  /// The theme list is not a `ConfigurationSetting`, so search knows it by these words.
  private static let themeSearchWords =
    "theme colour color dark light ghostty open vsx installed palette"

  private var matchesTheme: Bool {
    Self.themeSearchWords.localizedCaseInsensitiveContains(navigation.search)
  }

  /// Programs are not settings, so search knows the page by their names and commands.
  private var matchesPrograms: Bool {
    (["programs", "command"]
      + configuration.current.config.terminal.programs.flatMap { [$0.name, $0.command] })
      .contains { $0.localizedCaseInsensitiveContains(navigation.search) }
  }

  @ViewBuilder private var searchResults: some View {
    if matches.isEmpty && !matchesTheme && !matchesPrograms {
      Section { Text("No settings match your search.").foregroundStyle(IbudoTheme.secondaryText) }
    }
    ForEach(ConfigurationSettingCategory.allCases, id: \.rawValue) { category in
      let settings = matches.filter { $0.category == category }
      let showsTheme = category == .appearance && matchesTheme
      if !settings.isEmpty || showsTheme {
        Section {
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
        } header: {
          SettingsSectionHeader(category.rawValue)
        }
      }
    }
    if matchesPrograms {
      Section {
        Button {
          navigation.select(SettingsNavigationModel.programsCategory)
        } label: {
          LabeledContent {
            Image(systemName: "chevron.forward").foregroundStyle(IbudoTheme.tertiaryText)
          } label: {
            Text("Programs")
          }.contentShape(Rectangle())
            .padding(.vertical, IbudoTheme.scaledExtra(4))
        }.buttonStyle(.plain)
      } header: {
        SettingsSectionHeader(SettingsNavigationModel.programsCategory)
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
          "Changes reload open terminals, including SSH and forwarded ones."
      )
      settingsSection("Behavior", settings: [.lastPaneExit, .newPanePosition, .newTabPosition, .paneResizeStep])
      settingsSection(
        "Tool detection", settings: [.nvimDiscovery, .tmuxDiscovery],
        footer: "Changes apply to terminals you open afterwards.")
    case ConfigurationSettingCategory.browser.rawValue:
      settingsSection(
        nil, settings: [.searchEngine, .pullRequestDestination, .terminalLinkDestination])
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
        nil, settings: [.notificationsEnabled, .notificationSound, .dockBadge])
    case ConfigurationSettingCategory.keybindings.rawValue:
      keymapSettings
    case ConfigurationSettingCategory.startupAndStorage.rawValue:
      settingsSection("Startup", settings: [.restoreOnStartup])
      if let updater = AppUpdater.shared { UpdatesSettingsView(updater: updater) }
      settingsSection("Storage", settings: [.githubCacheTTL, .runtimeLogRetention])
      settingsSection("Downloads", settings: [.downloadsDirectory])
    default:
      EmptyView()
    }
  }

  @ViewBuilder private var keymapSettings: some View {
    Section {
      KeybindingLeaderRow(editor: editor, configuration: configuration)
        .id(ConfigurationSetting.leader)
      ForEach([ConfigurationSetting.leaderTimeout, .paletteNumberHintDelay]) { setting in
        SettingsFieldView(
          setting: setting, configuration: configuration,
          field: navigation.draft(for: setting, configuration: configuration),
          fontFamilies: navigation.fontFamilies
        )
        .id(setting)
      }
    } header: {
      SettingsSectionHeader("Leader and hints")
    }
    Section {
      SettingsSourceFileRow(configuration: configuration, file: .keymap)
    } header: {
      SettingsSectionHeader("Keymap file")
    } footer: {
      SettingsHelpText("Keybindings apply when you save the file.")
    }
  }

  private func settingsSection(
    _ title: String?, settings: [ConfigurationSetting], footer: String? = nil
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
      Section {
        SettingsSourceFileRow(configuration: configuration, file: .config)
        SettingsSourceFileRow(configuration: configuration, file: .keymap)
      } header: {
        SettingsSectionHeader("Files")
      }
      Section {
        if configuration.current.diagnostics.isEmpty {
          Text("No current source diagnostics.").foregroundStyle(IbudoTheme.secondaryText)
        } else {
          // One form row: as separate rows, the form draws them without their card.
          VStack(alignment: .leading, spacing: IbudoTheme.scaled(10)) {
            ForEach(
              Array(configuration.current.diagnostics.prefix(100).enumerated()), id: \.offset
            ) { _, diagnostic in
              diagnosticRow(diagnostic)
            }
          }
        }
      } header: {
        SettingsSectionHeader("Diagnostics")
      }
      if !configuration.current.unknownKeys.isEmpty {
        Section {
          ForEach(Array(configuration.current.unknownKeys.enumerated()), id: \.offset) { _, key in
            Text(key).textSelection(.enabled)
          }
        } header: {
          SettingsSectionHeader("Unknown keys", warns: true)
        } footer: {
          SettingsHelpText(
            "ibùdó doesn't use these keys in config.toml. Check the spelling, or remove them.")
        }
      }
      if let summary = configuration.terminalSummary {
        Section {
          LabeledContent("Applied", value: String(summary.appliedCount))
          LabeledContent("Unchanged", value: String(summary.unchangedCount))
          LabeledContent("Skipped", value: String(summary.skippedCount))
          LabeledContent("Failed") {
            Text(String(summary.failedCount))
              .foregroundStyle(summary.failedCount > 0 ? IbudoTheme.error : IbudoTheme.foreground)
          }
        } header: {
          SettingsSectionHeader("Last terminal reload")
        }
      }
    }
  }

  private func diagnosticRow(_ diagnostic: ConfigurationDiagnostic) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(6)) {
      SettingsProblemIcon(
        color: diagnostic.severity == .warning ? IbudoTheme.warning : IbudoTheme.error)
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
        Text(String(diagnostic.summary.prefix(2000)))
        SettingsHelpText(
          [diagnostic.domain.rawValue, diagnostic.severity.rawValue, diagnostic.location]
            .compactMap { $0 }.joined(separator: " · "))
        SettingsHelpText(
          "Recovery: \(diagnostic.recovery.rawValue). Open the source, correct it, then Reload Files."
        )
      }.textSelection(.enabled)
    }
  }
}

/// A config source with its path, its load problem if any, and the button that opens it.
struct SettingsSourceFileRow: View {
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
    Self.editorBundleIDs.compactMap {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    }
  }
  private var isMissing: Bool { !FileManager.default.fileExists(atPath: url.path) }

  private var problem: (text: String, color: Color)? {
    if isMissing { return ("Missing. ibùdó uses the defaults.", IbudoTheme.warning) }
    let domain: DiagnosticDomain = file == .config ? .config : .keymap
    if configuration.isNotLoaded(domain) {
      return (
        "Not loaded. ibùdó uses the last valid values, or the defaults.", IbudoTheme.error
      )
    }
    return configuration.current.diagnostics.contains { $0.domain == domain }
      ? ("Loaded with problems.", IbudoTheme.warning) : nil
  }

  var body: some View {
    LabeledContent {
      HStack(spacing: 4) {
        if isMissing {
          Button {
            Task { await configuration.createDefault(file) }
          } label: {
            Text("Create Default File").font(IbudoTheme.swiftUIFont(size: 13))
          }
        } else {
          openControls
        }
      }
      .fixedSize()
    } label: {
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
        Text(file == .config ? "Config" : "Keymap")
        HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(4)) {
          SettingsHelpText(NSString(string: url.path).abbreviatingWithTildeInPath)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          if problem == nil { SettingsHelpText("· loaded") }
        }
        if let problem { SettingsHelpText(problem.text, color: problem.color) }
      }
    }
  }

  @ViewBuilder private var openControls: some View {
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
