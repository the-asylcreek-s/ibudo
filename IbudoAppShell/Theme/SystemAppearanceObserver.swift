import AppKit
import IbudoCore

/// Reports macOS switching between light and dark.
///
/// `NSApp.effectiveAppearance` cannot be used: `ThemeState` forces `NSApp.appearance` to the theme's
/// variant, so it never follows the system. Instead this listens for the system's distributed
/// notification and re-reads the setting, and also re-reads whenever the app becomes active, in case
/// the notification was missed while the app was in the background.
@MainActor
public final class SystemAppearanceObserver {
  public static let notificationName = Notification.Name("AppleInterfaceThemeChangedNotification")

  /// `AppleInterfaceStyle` is "Dark" in dark mode and absent in light mode.
  public static func readSystemAppearance(
    defaults: UserDefaults = .standard
  ) -> ThemeDefinition.Appearance {
    defaults.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
  }

  private let read: @MainActor () -> ThemeDefinition.Appearance
  private let onChange: @MainActor (ThemeDefinition.Appearance) -> Void
  private var last: ThemeDefinition.Appearance
  private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

  public init(
    systemCenter: NotificationCenter = DistributedNotificationCenter.default(),
    appCenter: NotificationCenter = .default,
    read: @escaping @MainActor () -> ThemeDefinition.Appearance = {
      SystemAppearanceObserver.readSystemAppearance()
    },
    onChange: @escaping @MainActor (ThemeDefinition.Appearance) -> Void
  ) {
    self.read = read
    self.onChange = onChange
    last = read()
    let observed: [(NotificationCenter, Notification.Name)] = [
      (systemCenter, Self.notificationName),
      (appCenter, NSApplication.didBecomeActiveNotification),
    ]
    for (center, name) in observed {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.check() }
      }
      tokens.append((center, token))
    }
  }

  public func stop() {
    for (center, token) in tokens { center.removeObserver(token) }
    tokens = []
  }

  private func check() {
    let appearance = read()
    guard appearance != last else { return }
    last = appearance
    onChange(appearance)
  }
}
