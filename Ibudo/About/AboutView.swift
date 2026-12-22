import AppKit
import IbudoAppShell
import SwiftUI

/// What the About window says about this copy of the app.
enum AppDetails {
  static let name = info("CFBundleDisplayName")
  static let version = "Version \(info("CFBundleShortVersionString")) (\(info("CFBundleVersion")))"

  /// The text for a bug report.
  static func summary(serverVersion: String?) -> String {
    [
      "\(name) \(version)", serverVersion.map { "Server \($0)" },
      "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
    ].compactMap { $0 }.joined(separator: "\n")
  }

  private static func info(_ key: String) -> String {
    Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
  }
}

struct AboutView: View {
  private static let repository = URL(string: "https://github.com/the-asylcreek-s/ibudo")!

  let remoteServers: RemoteServersRuntime?
  @State private var copies = 0
  @State private var showsCopied = false

  private var serverVersion: String? { remoteServers?.snapshot?.local.serverVersion }

  var body: some View {
    VStack(spacing: 0) {
      WordmarkView()
      Button {
        guard NSPasteboard.general.replaceContents(
          withText: AppDetails.summary(serverVersion: serverVersion))
        else { return }
        copies += 1
      } label: {
        VStack(spacing: IbudoTheme.scaled(2)) {
          Text(showsCopied ? "Copied" : versionLine).foregroundStyle(IbudoTheme.primaryText)
          if let serverVersion {
            Text("Server \(serverVersion)")
              .font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Copy the version details")
      .padding(.top, IbudoTheme.scaled(14))

      HStack(spacing: IbudoTheme.scaled(18)) {
        Link("Release Notes", destination: Self.repository.appending(path: "releases"))
        Link("Source Code", destination: Self.repository)
      }
      .font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
      .padding(.top, IbudoTheme.scaled(30))
      Text("© \(year) \(Text("asylcreek").font(.custom("MapleMono-Italic", size: IbudoTheme.scaled(11))))")
        .font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.tertiaryText)
        .padding(.top, IbudoTheme.scaled(8))
    }
    .font(IbudoTheme.swiftUIFont(size: 13))
    .padding(.horizontal, 24).padding(.top, 44).padding(.bottom, 20)
    .frame(width: IbudoTheme.scaled(408))
    .background(SettingsWindowBackground())
    .task(id: copies) {
      guard copies > 0 else { return }
      showsCopied = true
      try? await Task.sleep(for: .seconds(1.5))
      if !Task.isCancelled { showsCopied = false }
    }
  }

  private var year: String {
    String(Calendar(identifier: .gregorian).component(.year, from: .now))
  }

  private var versionLine: String {
    #if DEBUG
      "Debug build · \(AppDetails.version)"
    #else
      AppDetails.version
    #endif
  }
}

@MainActor
final class AboutWindowController: NSWindowController {
  static let shared = AboutWindowController()

  private init() {
    let window = AuxiliaryPanel(
      contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = "About \(AppDetails.name)"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.isOpaque = false
    window.backgroundColor = .clear
    // Settings floats, so a normal window would open behind it.
    window.isFloatingPanel = true
    window.hidesOnDeactivate = true
    window.isReleasedWhenClosed = false
    window.identifier = NSUserInterfaceItemIdentifier("ibudo.about")
    super.init(window: window)
  }

  required init?(coder: NSCoder) { nil }

  func present(remoteServers: RemoteServersRuntime?) {
    guard let window else { return }
    if !window.isVisible {
      let content = NSHostingController(rootView: AboutView(remoteServers: remoteServers))
      content.sizingOptions = .preferredContentSize
      // The content runs under the title bar, so it must not grow by the title bar's height.
      content.safeAreaRegions = []
      window.contentViewController = content
      window.layoutIfNeeded()
      window.center()
    }
    window.makeKeyAndOrderFront(nil)
  }
}
