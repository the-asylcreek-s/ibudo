import SwiftUI

struct ActivityDiagnosticsPanelView: View {
  @State private var controller: ActivityDiagnosticsPanelController
  @State private var viewerDiagnostics: ActivityDiagnosticsPanelController?
  @State private var refreshTask: Task<Void, Never>?
  private let unavailable: Bool
  private let makeViewerDiagnostics: (() -> ActivityDiagnosticsPanelController)?

  init(
    makeController: () -> ActivityDiagnosticsPanelController,
    unavailable: Bool = false,
    makeViewerDiagnostics: (() -> ActivityDiagnosticsPanelController)? = nil
  ) {
    _controller = State(initialValue: makeController())
    self.unavailable = unavailable
    self.makeViewerDiagnostics = makeViewerDiagnostics
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      IbudoSegmentedControl(
        selection: controller.showsDiagnostics,
        segments: [(false, "Activity"), (true, "Diagnostics")],
        fontSize: 12,
        accessibilityLabel: "Activity view",
        accessibilityIdentifier: "activity.navigation"
      ) { showsDiagnostics in
        if showsDiagnostics && viewerDiagnostics == nil {
          viewerDiagnostics = makeViewerDiagnostics?()
        }
        controller.navigate(toDiagnostics: showsDiagnostics)
      }
      if controller.showsDiagnostics {
        diagnostics(viewerDiagnostics ?? controller)
      } else if unavailable {
        ThemedUnavailableView("Activity unavailable", systemImage: "clock")
      } else {
        if controller.showsOwnerHealth {
          DisclosureGroup("Recording health") {
            ForEach(
              ActivityDiagnosticsReportFormatter.ownerRecording(controller.ownerHealth), id: \.self
            ) {
              Text($0).font(AppChromeStyle.bodyFont(size: 11)).frame(
                maxWidth: .infinity, alignment: .leading)
            }
          }
          .task(id: controller.eventRequest) { await controller.refreshOwnerHealth() }
        }
        ActivityHistoryView(controller: controller)
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .accessibilityIdentifier("activity.panel")
    .onAppear { controller.openActivity() }
    .onDisappear {
      refreshTask?.cancel()
      controller.deactivate()
      viewerDiagnostics?.deactivate()
    }
  }

  private func diagnostics(_ controller: ActivityDiagnosticsPanelController) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Diagnostics").font(AppChromeStyle.titleFont(size: 13))
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") {
          refreshTask?.cancel()
          refreshTask = Task { await controller.refresh() }
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("diagnostics.refresh")
        .help("Refresh diagnostics")
        Button("Copy report", systemImage: "doc.on.doc") { controller.copyReport() }
          .labelStyle(.iconOnly)
          .disabled(controller.snapshot == nil)
          .accessibilityIdentifier("diagnostics.copy")
          .help("Copy report")
      }
      Text("App-wide diagnostics").font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(
        IbudoTheme.secondaryText)
      if controller.isRefreshing { ProgressView("Reading diagnostics…").controlSize(.small) }
      if let message = controller.message {
        Text(message).font(AppChromeStyle.bodyFont(size: 11)).accessibilityIdentifier(
          "diagnostics.feedback")
      }
      if let snapshot = controller.snapshot {
        Text("Captured \(snapshot.capturedAt.formatted(date: .abbreviated, time: .standard))")
          .font(AppChromeStyle.bodyFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(ActivityDiagnosticsReportFormatter.sections(snapshot), id: \.title) { section in
              ActivityDiagnosticsSectionView(section: section)
            }
          }
        }
      } else if !controller.isRefreshing {
        Text("No report captured. Refresh to read diagnostics.").foregroundStyle(IbudoTheme.secondaryText)
      }
      Spacer(minLength: 0)
    }
    .accessibilityIdentifier("diagnostics.panel")
    .task { await controller.activate() }
    .onDisappear { refreshTask?.cancel() }
  }
}

private struct ActivityDiagnosticsSectionView: View {
  let section: ActivityDiagnosticsReportFormatter.Section
  @State private var expanded = false

  var body: some View {
    DisclosureGroup(section.title, isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 5) {
        ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
          Text(line).font(AppChromeStyle.bodyFont(size: 11)).frame(
            maxWidth: .infinity, alignment: .leading)
        }
      }
      .textSelection(.enabled)
      .padding(.top, 6)
    }
    .accessibilityIdentifier("diagnostics.section.\(section.title)")
  }
}
