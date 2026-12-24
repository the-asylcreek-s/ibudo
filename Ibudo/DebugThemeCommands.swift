#if DEBUG
  import IbudoAppShell
  import IbudoCore
  import OSLog
  import SwiftUI

  /// Debug-only menu that swaps the active theme through the same path as the config, to check live
  /// recolouring of the chrome, syntax and terminals. ⌃⌥⌘1–6 reach the items without the menu, which
  /// GUI test agents cannot open.
  struct DebugThemeCommands: Commands {
    var body: some Commands {
      CommandMenu("Debug Theme") {
        ForEach(Array(Self.themes.enumerated()), id: \.element.id) { index, theme in
          Button(theme.name) {
            let coordinator = AppThemeCoordinator.shared
            let changed = coordinator.apply(
              ThemeResolution(
                theme: theme, qualifiedID: theme.id, origin: .picked, writesTerminalOverrides: true))
            if changed { coordinator.reloadTerminals() }
          }
          .keyboardShortcut(Self.shortcut(index))
        }
        ForEach(Array(Self.bundled.enumerated()), id: \.element.id) { index, entry in
          Button(entry.name) { Task { await AppThemeCoordinator.shared.pick(entry.id) } }
            .keyboardShortcut(Self.shortcut(Self.themes.count + index))
        }
        Button("Open VSX: Gruvbox Light Hard") { Task { await Self.applyOpenVSXGruvboxLightHard() } }
          .keyboardShortcut(Self.shortcut(Self.themes.count + Self.bundled.count))
      }
    }

    /// Searches Open VSX, installs jdinhlife's Gruvbox Light Hard into the config's themes directory
    /// and applies it. Network and disk: only for a deliberate manual check.
    private static func applyOpenVSXGruvboxLightHard() async {
      let logger = Logger(subsystem: "com.ibudo.app", category: "OpenVSXDebug")
      let start = ContinuousClock.now
      do {
        let results = try await OpenVSXThemeClient().search("gruvbox").extensions
        let variants = results.first { $0.id == "jdinhlife/gruvbox" }?.variants ?? []
        guard let variant = variants.first(where: { $0.label == "Gruvbox Light Hard" }) else {
          logger.error("Gruvbox Light Hard not found among \(results.count) results")
          return
        }
        try await AppThemeCoordinator.shared.applyOpenVSX(variant)
        logger.notice(
          "Applied \(variant.id, privacy: .public); \(variants.count) variants, \(start.duration(to: .now).formatted(), privacy: .public)"
        )
      } catch {
        logger.error("Open VSX theme failed: \(String(describing: error), privacy: .public)")
      }
    }

    private static func shortcut(_ index: Int) -> KeyboardShortcut {
      KeyboardShortcut(
        KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option, .control])
    }

    private static let themes: [ThemeDefinition] = [.gruvboxDark, .gruvboxLight, .loudTest]
    private static let bundled = [
      (id: "bundled:gruvbox-dark-hard", name: "Bundled Gruvbox Dark Hard"),
      (id: "bundled:gruvbox-light-hard", name: "Bundled Gruvbox Light Hard"),
    ]
  }

  extension ThemeDefinition {
    fileprivate static let gruvboxLight = ThemeDefinition(
      id: "debug-gruvbox-light",
      name: "Gruvbox Light",
      appearance: .light,
      chrome: Chrome(
        background: debugColor("#f9f5d7"), foreground: debugColor("#3c3836"),
        accent: debugColor("#076678"), selectedText: debugColor("#b57614"),
        error: debugColor("#9d0006"), warning: debugColor("#af3a03"),
        success: debugColor("#79740e")),
      terminal: Terminal(
        background: debugColor("#f9f5d7"), foreground: debugColor("#3c3836"),
        palette: debugPalette([
          "#f9f5d7", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#7c6f64",
          "#928374", "#9d0006", "#79740e", "#b57614", "#076678", "#8f3f71", "#427b58", "#3c3836",
        ])))

    /// Partial palette on purpose: the rest falls back to Gruvbox Dark.
    fileprivate static let loudTest = ThemeDefinition(
      id: "debug-loud-test",
      name: "Loud Test",
      appearance: .dark,
      chrome: Chrome(
        background: debugColor("#2a0030"), foreground: debugColor("#ffffff"),
        accent: debugColor("#00e5ff"), selectedText: debugColor("#ff00ff"),
        error: debugColor("#ff1744"), warning: debugColor("#ff9100"),
        success: debugColor("#00e676")),
      terminal: Terminal(
        palette: [
          9: debugColor("#ff1744"), 11: debugColor("#ffea00"), 12: debugColor("#00e5ff"),
          13: debugColor("#ff00ff"), 14: debugColor("#00e676"),
        ]))

    private static func debugColor(_ hex: String) -> ThemeColor { ThemeColor(hex: hex)! }

    private static func debugPalette(_ hexes: [String]) -> [Int: ThemeColor] {
      Dictionary(uniqueKeysWithValues: hexes.enumerated().map { ($0.offset, debugColor($0.element)) })
    }
  }
#endif
