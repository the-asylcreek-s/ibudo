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
    Section("Updates") {
      Toggle(isOn: $checksAutomatically) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Check for updates automatically")
          Text("Once a day. Ibudo asks before it installs an update.")
            .foregroundStyle(IbudoTheme.secondaryText)
        }
      }
      .onChange(of: checksAutomatically) { _, enabled in updater.checksAutomatically = enabled }
    }
  }
}
