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

  /// Set while the Keybindings page shows its list, which scrolls on its own.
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
    SettingsForm {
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
        navigation.isWindowOpen, let remoteServers
      {
        ServersSettingsView(runtime: remoteServers, showsAddServer: $navigation.showsAddServer)
      } else {
        settingsControls
      }
    }
    // Each page, and each search, opens at its top.
    .id(navigation.search.isEmpty ? navigation.category : "search")
  }

  @ViewBuilder private func keybindingList(_ routing: CommandRoutingRuntime) -> some View {
    if needsAttention {
      SettingsSections { attentionSection }.padding(.horizontal, SettingsStyle.margin)
    }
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

  private var matchingCategories: [ConfigurationSettingCategory] {
    let matched = Set(matches.map(\.category))
    return ConfigurationSettingCategory.allCases.filter {
      matched.contains($0) || ($0 == .appearance && matchesTheme)
    }
  }

  @ViewBuilder private var searchResults: some View {
    if matches.isEmpty && !matchesTheme && !matchesPrograms {
      Section { Text("No settings match your search.").foregroundStyle(IbudoTheme.secondaryText) }
    }
    // Filtered before the loop: when an `if` inside it leaves out the first category, SwiftUI takes
    // the next one's heading for a row.
    ForEach(matchingCategories, id: \.rawValue) { category in
      Section {
        if category == .appearance && matchesTheme {
          result("Theme") { navigation.revealThemes() }
        }
        ForEach(matches.filter { $0.category == category }) { setting in
          result(setting.label) { navigation.reveal(setting) }.help(setting.help)
        }
      } header: {
        SettingsSectionHeader(category.rawValue)
      }
    }
    if matchesPrograms {
      Section {
        result("Programs") { navigation.select(SettingsNavigationModel.programsCategory) }
      } header: {
        SettingsSectionHeader(SettingsNavigationModel.programsCategory)
      }
    }
  }

  private func result(_ title: String, open: @escaping () -> Void) -> some View {
    Button(action: open) {
      LabeledContent {
        Image(systemName: "chevron.forward").font(IbudoTheme.iconFont(size: 10, weight: .semibold))
          .foregroundStyle(IbudoTheme.tertiaryText)
      } label: {
        Text(title)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder private var settingsControls: some View {
    switch navigation.category {
    case ConfigurationSettingCategory.general.rawValue:
      Section {
        field(.restoreOnStartup)
        if let updater = AppUpdater.shared { UpdatesSettingsView(updater: updater) }
      } header: {
        SettingsSectionHeader("Startup")
      }
      settingsSection(
        "Notifications", settings: [.notificationsEnabled, .notificationSound, .dockBadge])
      settingsSection(
        "Links", settings: [.searchEngine, .pullRequestDestination, .terminalLinkDestination])
      settingsSection(
        "Storage", settings: [.downloadsDirectory, .githubCacheTTL, .runtimeLogRetention])
    case ConfigurationSettingCategory.appearance.rawValue:
      AppearanceSettingsView(configuration: configuration, navigation: navigation)
    case ConfigurationSettingCategory.terminal.rawValue:
      settingsSection(
        "Ghostty", settings: [.ghosttyReadUserConfig, .ghosttyConfigPath, .shellIntegration])
      settingsSection(
        "Panes and tabs",
        settings: [.lastPaneExit, .newPanePosition, .newTabPosition, .paneResizeStep])
      settingsSection(
        "Detection", settings: [.nvimDiscovery, .tmuxDiscovery],
        footer: "Changes apply to terminals you open afterwards.")
    case ConfigurationSettingCategory.filesAndGit.rawValue:
      settingsSection(
        "Files panel", settings: [.showDotfiles, .showNoise, .noise],
        footer: "Show dotfiles and Show noise apply to workspace tabs you open afterwards."
      )
      settingsSection("File preview", settings: [.previewWrapLines, .previewMarkdown])
      settingsSection("Git panel", settings: [.showAuthorPhotos])
    case ConfigurationSettingCategory.keybindings.rawValue:
      keymapSettings
    default:
      EmptyView()
    }
  }

  @ViewBuilder private var keymapSettings: some View {
    Section {
      KeybindingLeaderRow(editor: editor, configuration: configuration)
        .id(ConfigurationSetting.leader)
      field(.leaderTimeout)
      field(.paletteNumberHintDelay)
      SettingsSourceFileRow(configuration: configuration, file: .keymap)
    } header: {
      SettingsSectionHeader("Leader and hints")
    }
  }

  private func field(_ setting: ConfigurationSetting) -> some View {
    SettingsFieldView(
      setting: setting, configuration: configuration,
      field: navigation.draft(for: setting, configuration: configuration),
      fontFamilies: navigation.fontFamilies
    )
    .id(setting)
  }

  private func settingsSection(
    _ title: String, settings: [ConfigurationSetting], footer: String? = nil
  ) -> some View {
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
        LabeledContent {
          Button {
            Task { await configuration.reloadFiles(forceTerminalReload: true) }
          } label: {
            Text("Reload Files").font(IbudoTheme.swiftUIFont(size: 13))
          }
        } label: {
          VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
            Text("Reload")
            SettingsHelpText("Saved changes apply by themselves. This also reloads open terminals.")
          }
        }
      } header: {
        SettingsSectionHeader("Files")
      }
      Section {
        if configuration.current.diagnostics.isEmpty {
          Text("No current source diagnostics.").foregroundStyle(IbudoTheme.secondaryText)
        } else {
          ForEach(
            Array(configuration.current.diagnostics.prefix(100).enumerated()), id: \.offset
          ) { _, diagnostic in
            diagnosticRow(diagnostic)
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
