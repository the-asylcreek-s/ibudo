import Bonsplit
import IbudoCore
import Observation
import SwiftUI

/// Connection progress of every SSH pane on screen, published by the panes. Pane headers show it
/// as a dot on the profile badge, with the details a hover away.
@MainActor
@Observable
public final class SSHPaneConnectionStatusCenter {
  public static let shared = SSHPaneConnectionStatusCenter()

  struct Entry {
    /// The pane view that published it; a moved pane's new view publishes before the old one goes.
    let publisher: UUID
    let progress: SSHStartupProgress?
    let profileLabel: String
    let actions: SSHPaneConnectionActions
  }

  private(set) var entries: [PaneContentID: Entry] = [:]
  private struct Observer {
    weak var owner: AnyObject?
    let handler: (PaneContentID, SSHConnectionAttention?) -> Void
  }
  @ObservationIgnored private var observers: [Observer] = []

  private init() {}

  /// `handler` receives every attention change until `owner` goes away.
  public func observe(
    _ owner: AnyObject, _ handler: @escaping (PaneContentID, SSHConnectionAttention?) -> Void
  ) {
    observers.removeAll { $0.owner == nil || $0.owner === owner }
    observers.append(Observer(owner: owner, handler: handler))
  }

  func attention(for id: PaneContentID) -> SSHConnectionAttention? {
    entries[id]?.progress?.attention
  }

  func publish(_ id: PaneContentID, _ entry: Entry?) {
    let old = attention(for: id)
    entries[id] = entry
    let new = attention(for: id)
    guard old != new else { return }
    observers.removeAll { $0.owner == nil }
    for observer in observers { observer.handler(id, new) }
  }

  func withdraw(_ id: PaneContentID, publisher: UUID) {
    guard entries[id]?.publisher == publisher else { return }
    publish(id, nil)
  }
}

/// What an SSH pane offers when its connection or remote helper is down.
public struct SSHPaneConnectionActions {
  let reconnect: @MainActor () async -> Bool
  let retryHelper: (@MainActor () -> Bool)?

  public init(
    reconnect: @escaping @MainActor () async -> Bool,
    retryHelper: (@MainActor () -> Bool)?
  ) {
    self.reconnect = reconnect
    self.retryHelper = retryHelper
  }
}

/// Publishes the pane's connection to the status center and covers the pane when the connection
/// or its remote helper is down. A nil `profileLabel` marks a pane with no connection to report.
public struct SSHPaneConnectionStatusModifier: ViewModifier {
  let paneContentID: PaneContentID
  let progress: SSHStartupProgress?
  let profileLabel: String?
  let actions: SSHPaneConnectionActions
  @State private var publisher = UUID()

  public init(
    paneContentID: PaneContentID, progress: SSHStartupProgress?, profileLabel: String?,
    actions: SSHPaneConnectionActions
  ) {
    self.paneContentID = paneContentID
    self.progress = progress
    self.profileLabel = profileLabel
    self.actions = actions
  }

  public func body(content: Content) -> some View {
    content
      .overlay {
        if let progress, let profileLabel {
          SSHConnectionOverlay(progress: progress, profileLabel: profileLabel, actions: actions)
        }
      }
      .onChange(of: progress, initial: true) { publish() }
      .onChange(of: profileLabel) { publish() }
      .onDisappear {
        SSHPaneConnectionStatusCenter.shared.withdraw(paneContentID, publisher: publisher)
      }
  }

  private func publish() {
    SSHPaneConnectionStatusCenter.shared.publish(
      paneContentID,
      profileLabel.map {
        .init(publisher: publisher, progress: progress, profileLabel: $0, actions: actions)
      })
  }
}

/// A finished connection dims the pane behind a centred card. A dead remote helper leaves the shell
/// usable, so its card sits at the top and can be dismissed until the helper fails again.
private struct SSHConnectionOverlay: View {
  let progress: SSHStartupProgress
  let profileLabel: String
  let actions: SSHPaneConnectionActions
  @State private var dismissedFailure: SSHStartupPhase?

  var body: some View {
    Group {
      if progress.connectionIsOver {
        ZStack {
          Color.black.opacity(0.45)
          card(dismissible: false)
        }
      } else if progress.attention == .helperDown, dismissedFailure != progress.phase {
        VStack {
          card(dismissible: true).padding(.top, 10)
          Spacer(minLength: 0)
        }
      }
    }
    .chromeAnimation(.easeInOut(duration: 0.2), value: progress.phase)
    .chromeAnimation(.easeInOut(duration: 0.2), value: dismissedFailure)
    .onChange(of: progress.processGeneration) { _, _ in dismissedFailure = nil }
    .onChange(of: progress.capabilityGeneration) { _, _ in dismissedFailure = nil }
  }

  private func card(dismissible: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Label(profileLabel, systemImage: "bolt.horizontal.circle")
          .font(AppChromeStyle.titleFont(size: 13))
          .foregroundStyle(dismissible ? AppChromeStyle.secondaryText : IbudoTheme.error)
        Spacer(minLength: 0)
        if dismissible {
          Button {
            dismissedFailure = progress.phase
          } label: {
            Image(systemName: "xmark").font(IbudoTheme.iconFont(size: 10, weight: .semibold))
          }
          .buttonStyle(.plain)
          .help("Dismiss until the remote helper fails again")
          .accessibilityLabel("Dismiss")
          .pointingHandCursor()
        }
      }
      .padding(.horizontal, 10)
      .padding(.top, 12)
      SSHConnectionDetailsView(
        progress: progress, profileLabel: profileLabel, reconnect: actions.reconnect,
        retryHelper: actions.retryHelper)
    }
    .padding(6)
    .frame(width: 360, alignment: .leading)
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
    .transition(.opacity)
  }
}

/// The hover card of a pane's profile badge.
private struct SSHPaneConnectionCard: View {
  let paneContentID: PaneContentID

  var body: some View {
    if let entry = SSHPaneConnectionStatusCenter.shared.entries[paneContentID] {
      VStack(alignment: .leading, spacing: 0) {
        Text(entry.profileLabel)
          .font(AppChromeStyle.titleFont(size: 12))
          .padding(.horizontal, 10)
          .padding(.top, 10)
        SSHConnectionDetailsView(
          progress: entry.progress, profileLabel: entry.profileLabel,
          reconnect: entry.actions.reconnect, retryHelper: entry.actions.retryHelper)
      }
      .frame(width: 320, alignment: .leading)
    }
  }
}

extension BonsplitWorkspaceTabSurface {
  /// Applies current SSH status to tabs. A page or file from an SSH host shows the state of the SSH
  /// pane it comes through.
  public func refreshSSHAttention(
    ofPagesThrough sshPane: (PaneContentID) -> SSHConnectionAttention? = { _ in nil }
  ) {
    for (tabID, paneID) in tabIDMap {
      let attention =
        sshSourcePaneID(of: paneID).map(sshPane)
        ?? SSHPaneConnectionStatusCenter.shared.attention(for: paneID)
      controller.updateTab(tabID, leadingBadgeTone: .some(attention.map(Self.badgeTone)))
    }
  }

  func installSSHBadgePopover() {
    controller.leadingBadgePopover = { [weak self] tabID in
      guard let self, let tabPaneID = tabIDMap[tabID] else { return nil }
      let paneID = sshSourcePaneID(of: tabPaneID) ?? tabPaneID
      guard SSHPaneConnectionStatusCenter.shared.entries[paneID] != nil
      else { return nil }
      return AnyView(SSHPaneConnectionCard(paneContentID: paneID))
    }
  }

  private func sshSourcePaneID(of paneID: PaneContentID) -> PaneContentID? {
    let pane = contentByID[paneID]
    return pane?.browserContext?.sshPaneID
      ?? pane?.filePreviewContext?.location.remote?.sourcePaneContentID
  }

  private static func badgeTone(_ attention: SSHConnectionAttention) -> TabStatusTone {
    switch attention {
    case .connecting: .warning
    case .helperDown: .caution
    case .lost: .error
    }
  }
}
