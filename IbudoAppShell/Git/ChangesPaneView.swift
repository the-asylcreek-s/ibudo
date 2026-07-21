import IbudoCore
import SwiftUI

public struct ChangesPaneView<Renderer: View>: View {
  public let model: ChangesPaneViewModel
  public let renderer: Renderer
  public let selectMode: (ChangesPaneDiffMode) -> Void
  public let refresh: () -> Void
  public let toggleFileRail: () -> Void
  public let retry: () -> Void

  public init(
    model: ChangesPaneViewModel,
    @ViewBuilder renderer: () -> Renderer,
    selectMode: @escaping (ChangesPaneDiffMode) -> Void,
    refresh: @escaping () -> Void,
    toggleFileRail: @escaping () -> Void,
    retry: @escaping () -> Void
  ) {
    self.model = model
    self.renderer = renderer()
    self.selectMode = selectMode
    self.refresh = refresh
    self.toggleFileRail = toggleFileRail
    self.retry = retry
  }

  public var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      renderer
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      statusStrip
    }
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      Text(model.repositoryLabel)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityIdentifier("changes.repository")
      Picker(
        "Source",
        selection: Binding(
          get: { model.selectedMode },
          set: selectMode
        )
      ) {
        ForEach(model.availableModes, id: \.rawValue) { mode in
          Text(mode.presentationLabel).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("changes.source-mode")
      Button("Refresh", action: refresh)
        .disabled(!model.canRefresh)
        .accessibilityIdentifier("changes.refresh")
      Button(model.fileRailToggleLabel, action: toggleFileRail)
        .accessibilityIdentifier("changes.file-rail-toggle")
    }
    .padding(8)
  }

  private var statusStrip: some View {
    HStack(spacing: 8) {
      if model.state.showsProgress {
        ProgressView().controlSize(.small)
      }
      Text(model.failureMessage ?? model.state.statusText)
        .lineLimit(2)
        .accessibilityIdentifier("changes.status")
      Spacer()
      if model.state.showsRetry {
        Button("Retry", action: retry)
          .accessibilityIdentifier("changes.retry")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }
}
