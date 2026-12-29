import IbudoAppShell
import SwiftUI

struct UpdatesSettingsView: View {
  let updater: AppUpdater
  @State private var checksAutomatically: Bool

  init(updater: AppUpdater) {
    self.updater = updater
    _checksAutomatically = State(initialValue: updater.checksAutomatically)
  }

  var body: some View {
    Toggle("Check for updates automatically", isOn: $checksAutomatically)
      .help("Once a day. ibùdó asks before it installs an update.")
      .onChange(of: checksAutomatically) { _, enabled in updater.checksAutomatically = enabled }
  }
}
