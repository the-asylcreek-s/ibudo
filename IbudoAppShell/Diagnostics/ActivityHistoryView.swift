import IbudoCore
import SwiftUI

struct ActivityHistoryView: View {
  let controller: ActivityDiagnosticsPanelController

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("All activity").font(AppChromeStyle.titleFont(size: 13))
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") { controller.refreshEvents() }
          .labelStyle(.iconOnly)
          .help("Refresh activity")
          .accessibilityIdentifier("activity.refresh")
      }
      if let error = controller.eventsError {
        VStack(alignment: .leading, spacing: 4) {
          Text(error).font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
          Button { controller.refreshEvents() } label: { Text("Retry").font(AppChromeStyle.bodyFont(size: 12)) }
        }.accessibilityIdentifier("activity.error")
      }
      if let message = controller.historyMessage {
        Text(message).font(AppChromeStyle.bodyFont(size: 11)).accessibilityIdentifier(
          "activity.feedback")
      }
      if controller.isReadingEvents {
        ProgressView("Reading activity…").controlSize(.small)
      }
      if controller.events.isEmpty && !controller.isReadingEvents && controller.eventsError == nil {
        ThemedUnavailableView(
          "No activity yet", systemImage: "clock",
          description: "App activity will appear here as it happens."
        )
        .transition(ChromeMotion.fade)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(controller.events) { event in
                ActivityHistoryRow(
                  event: event,
                  expanded: Binding(
                    get: { controller.expandedEventIDs.contains(event.id) },
                    set: { expanded in
                      ChromeMotion.animate { controller.setEventExpanded(expanded, id: event.id) }
                    }
                  ), copyRemotePath: { controller.copyRetainedRemotePath(eventID: event.id) }
                )
                .id(event.id)
                Divider()
              }
              if controller.hasOlderEvents {
                Button {
                  controller.refreshEvents(loadOlder: true)
                } label: {
                  Text("Load older activity").font(AppChromeStyle.bodyFont(size: 12))
                }
                  .disabled(controller.isReadingEvents)
                  .frame(maxWidth: .infinity).padding(.vertical, 12)
                  .accessibilityIdentifier("activity.older")
              }
            }
          }
          .onChange(of: controller.events) { _, _ in scrollToRevealedEvent(proxy) }
          .onChange(of: controller.revealRequest) { _, _ in scrollToRevealedEvent(proxy) }
          .onAppear { scrollToRevealedEvent(proxy) }
        }
      }
      Spacer(minLength: 0)
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .accessibilityIdentifier("activity.history")
    .task(id: controller.eventRequest) { await controller.watchEvents() }
  }

  private func scrollToRevealedEvent(_ proxy: ScrollViewProxy) {
    guard let id = controller.consumeRevealScrollTarget() else { return }
    ChromeMotion.animate(ChromeMotion.standard) { proxy.scrollTo(id, anchor: .top) }
  }
}

private struct ActivityHistoryRow: View {
  let event: ActivityHistoryEntry
  @Binding var expanded: Bool
  let copyRemotePath: () -> Void

  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 7) {
        if let message = event.message, !message.isEmpty { Text(message) }
        if let path = event.retainedRemotePath {
          detail(
            event.eventType == "ssh.file_upload" ? "Copied file path" : "Uploaded image path", path)
          Button(action: copyRemotePath) {
            Label(
              event.retainedPathIsDirectory
                ? "Copy remote directory"
                : event.retainedPathIsLocal ? "Copy local path" : "Copy remote paths",
              systemImage: "doc.on.doc"
            )
            .font(AppChromeStyle.bodyFont(size: 12))
          }
          .accessibilityIdentifier("activity.copy-remote-path.\(event.id)")
        }
        ForEach(event.context.details, id: \.label) { item in
          detail(item.label, item.value)
        }
        if let recovery = event.recovery { detail("Recovery", recoveryText(recovery)) }
        if let code = event.diagnosticCode { detail("Diagnostic code", code) }
        if let duration = event.durationMS { detail("Duration", "\(duration) ms") }
        detail("Time", event.occurredAt.formatted(date: .complete, time: .complete))
        detail("Source", event.producerLabel)
        if !event.eventType.isEmpty { detail("Event", event.eventType) }
        if let action = event.action { detail("Action", action) }
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, 6)
    } label: {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: outcome.symbol).foregroundStyle(outcome.color)
          .accessibilityHidden(true).frame(width: 16)
        VStack(alignment: .leading, spacing: 4) {
          Text(event.summary.isEmpty ? "Activity recorded" : event.summary)
            .font(AppChromeStyle.bodyFont(size: 12)).fixedSize(horizontal: false, vertical: true)
          if let target = event.context.summary, !event.summary.contains(target) {
            Text(target).font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
              .lineLimit(2).help(target)
          }
          HStack(spacing: 5) {
            Text(outcome.label)
            Text("·")
            Text(category)
            Spacer(minLength: 4)
            Text(event.occurredAt, format: .relative(presentation: .named, unitsStyle: .wide))
          }.font(AppChromeStyle.bodyFont(size: 10)).foregroundStyle(IbudoTheme.secondaryText)
        }
      }
    }
    .padding(.vertical, 10)
    .accessibilityIdentifier("activity.event.\(event.id)")
  }

  private func detail(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).foregroundStyle(IbudoTheme.secondaryText)
      Text(value).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var outcome: (label: String, symbol: String, color: Color) {
    switch event.status {
    case .started: ("Started", "circle.dotted", IbudoTheme.secondaryText)
    case .succeeded: ("Succeeded", "checkmark.circle", IbudoTheme.success)
    case .failed: ("Failed", "xmark.circle", IbudoTheme.error)
    case .blocked: ("Blocked", "pause.circle", IbudoTheme.warning)
    case .recovered: ("Recovered", "arrow.trianglehead.clockwise", IbudoTheme.success)
    }
  }

  private var category: String {
    switch event.category {
    case .ssh: "SSH"
    case .github: "GitHub"
    case .git: "Git"
    case .fileTree: "Files"
    case .remoteHelper: "Remote helper"
    case .keymap: "Keyboard"
    case .config: "Configuration"
    default: event.category.rawValue.capitalized
    }
  }

  private func recoveryText(_ recovery: RecoveryKind) -> String {
    switch recovery {
    case .retryable: "You can retry this operation."
    case .needsUserAction: "Action is required to continue."
    case .degraded: "The operation is running with reduced functionality."
    case .autoRecovered: "Ibudo recovered automatically."
    case .fatal: "The operation could not recover."
    }
  }
}
