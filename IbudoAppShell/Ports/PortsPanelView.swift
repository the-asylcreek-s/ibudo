import IbudoCore
import SwiftUI

struct PortsPanelView: View {
  let controller: PortsPanelController

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Ports").font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          Text(controller.hostLabel)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer()
        Button {
          Task { await controller.refresh() }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .disabled(controller.isRefreshing)
        .help("Refresh ports")
        .accessibilityLabel("Refresh ports")
        .accessibilityIdentifier("ports-refresh")
      }
      .padding(AppChromeStyle.innerPadding)
      Divider()
      content
    }
    .accessibilityIdentifier("ports-panel")
    .task { await controller.refresh() }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 10) {
      if controller.isRefreshing {
        HStack {
          ProgressView().controlSize(.small)
          Text("Refreshing ports…").font(AppChromeStyle.bodyFont(size: 11))
        }
      } else {
        HStack {
          if let scannedAt = controller.snapshot.scannedAt {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
              Text(lastChecked(scannedAt, at: timeline.date))
            }
          } else if controller.snapshot.status == .idle {
            Text("Not checked yet")
          }
          Spacer(minLength: 4)
          if controller.snapshot.scannedAt != nil {
            Text("\(controller.snapshot.listeners.count) ports")
          }
        }
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
      }
      if let message = statusMessage {
        Text(message)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      if let message = controller.actionMessage {
        Text(message).font(AppChromeStyle.bodyFont(size: 11)).accessibilityIdentifier(
          "ports-action-message"
        )
        .transition(ChromeMotion.fade)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(controller.snapshot.listeners) { listener in
            VStack(spacing: 0) {
              row(listener)
              Divider()
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
          }
        }
        .chromeAnimation(ChromeMotion.standard, value: controller.snapshot.listeners.map(\.id))
      }
      Text("URLs use HTTP. Some listeners are not web servers.")
        .font(AppChromeStyle.bodyFont(size: 10)).foregroundStyle(AppChromeStyle.secondaryText)
    }
    .padding(AppChromeStyle.innerPadding)
    .chromeAnimation(value: controller.isRefreshing)
  }

  private func row(_ listener: LocalPortListener) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(String(listener.port))
          .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
          .fixedSize()
        Spacer(minLength: 0)
        Text(listener.command ?? "Unknown process")
          .font(AppChromeStyle.bodyFont(size: 12))
          .lineLimit(1)
          .truncationMode(.middle)
      }
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(Array(Set(listener.endpoints.map(\.address))).sorted().joined(separator: ", "))
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        Spacer(minLength: 0)
        if let pid = listener.pid {
          Text("PID \(String(pid))").fixedSize()
        }
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button {
          perform(.copyURL, listener)
        } label: {
          Text("Copy URL").font(AppChromeStyle.bodyFont(size: 11))
        }
        .accessibilityLabel("Copy URL for port \(String(listener.port))")
        .accessibilityIdentifier("ports-copy-url-\(listener.id)")
        Button {
          perform(.openInSystemBrowser, listener)
        } label: {
          Label("Open", systemImage: "arrow.up.right")
            .font(AppChromeStyle.bodyFont(size: 11))
        }
        .help("Open in System Browser")
        .accessibilityLabel("Open port \(String(listener.port)) in System Browser")
      }
      .controlSize(.small)
      .disabled(controller.isRefreshing || controller.url(for: listener) == nil)
    }
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ports-listener-\(listener.id)")
  }

  private func perform(_ action: PortsPanelAction, _ listener: LocalPortListener) {
    controller.perform(action, listener: listener)
  }

  private func lastChecked(_ scannedAt: Date, at date: Date) -> String {
    let seconds = max(0, Int(date.timeIntervalSince(scannedAt)))
    if seconds < 5 { return "Last checked just now" }
    if seconds < 60 { return "Last checked \(seconds)s ago" }
    if seconds < 3600 { return "Last checked \(seconds / 60)m ago" }
    if seconds < 86400 { return "Last checked \(seconds / 3600)h ago" }
    return "Last checked \(seconds / 86400)d ago"
  }

  private var statusMessage: String? {
    switch controller.snapshot.status {
    case .idle, .ready:
      return nil
    case .empty:
      return "No TCP listeners found."
    case .unavailable:
      return controller.snapshot.listeners.isEmpty
        ? "Could not refresh ports. Try Refresh."
        : "Refresh failed. Showing results from the last successful scan."
    case .notConnected:
      return "This SSH pane is not connected. Reconnect it, then Refresh."
    case .helperNotReady:
      return "This SSH host's helper is not ready. Refresh to try again."
    case .helperOutdated:
      return "This SSH host's helper cannot list ports. Reconnect the pane, then Refresh."
    }
  }
}
