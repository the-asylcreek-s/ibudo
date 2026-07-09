import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelView: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void

  init(
    model: GitPanelModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    updateCommitDraft: @escaping (String) -> Void = { _ in }
  ) {
    self.model = model
    self.dispatch = dispatch
    self.updateCommitDraft = updateCommitDraft
  }

  var body: some View {
    VStack(spacing: 0) {
      GitPanelToolbar(title: model.title)

      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)

          GitPanelRepoSummary(model: model, dispatch: dispatch)

          if let inlineFailure = model.inlineFailure {
            GitPanelInlineFailureView(failure: inlineFailure)
          }

          GitPanelChangesList(model: model, dispatch: dispatch)

          if model.showsCommitControls {
            GitPanelCommitBox(
              model: model,
              dispatch: dispatch,
              updateCommitDraft: updateCommitDraft
            )
          }

          GitPanelRecentHistory(rows: model.recentHistory)
          GitPanelStashPreviewView(preview: model.stashPreview)
          GitPanelPREntry(title: model.prTitle, stateTitle: model.prStateTitle)
        }
        .padding(AppChromeStyle.innerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct GitPanelToolbar: View {
  let title: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
        .foregroundStyle(AppChromeStyle.secondaryText)

      Text(title)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)

      Spacer(minLength: 0)
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct GitPanelStatus: View {
  let title: String
  let detail: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)

      if let detail {
        Text(detail)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct GitPanelRepoSummary: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(spacing: 0) {
      ForEach(model.rows) { row in
        GitPanelInfoRow(row: row)
      }

      if let rootTrustTitle = model.rootTrustTitle {
        GitPanelInfoRow(row: GitPanelRow(label: "Trust", value: rootTrustTitle))
      }

      if let primaryActionTitle = model.primaryActionTitle {
        HStack(spacing: 8) {
          Text(primaryActionTitle)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.primaryText)

          Spacer(minLength: 0)

          GitPanelSmallButton(systemName: "rectangle.stack.badge.play", title: primaryActionTitle) {
            if let request = model.request(for: "git.open_changes") {
              _ = dispatch(request)
            }
          }
          .disabled(model.request(for: "git.open_changes") == nil)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
          SeparatorLine(axis: .horizontal)
        }
      }

      if let refreshTitle = model.refreshTitle, let refreshStateTitle = model.refreshStateTitle {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 3) {
            Text(refreshTitle)
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(AppChromeStyle.tertiaryText)
            Text(refreshStateTitle)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.primaryText)
          }

          Spacer(minLength: 0)

          GitPanelSmallButton(systemName: "arrow.clockwise", title: refreshTitle) {
            if let request = model.request(for: "git.refresh") {
              _ = dispatch(request)
            }
          }
          .disabled(model.request(for: "git.refresh") == nil)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
          SeparatorLine(axis: .horizontal)
        }
      }
    }
  }
}

private struct GitPanelInfoRow: View {
  let row: GitPanelRow

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(row.label)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .lineLimit(1)

      Text(row.value)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(2)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct GitPanelInlineFailureView: View {
  let failure: GitPanelInlineFailure

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(failure.message)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)

      Text(failure.recovery)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 2)
  }
}

private struct GitPanelChangesList: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let cleanStateTitle = model.cleanStateTitle {
        VStack(alignment: .leading, spacing: 3) {
          Text(cleanStateTitle)
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .foregroundStyle(AppChromeStyle.primaryText)

          if let cleanStateDetail = model.cleanStateDetail {
            Text(cleanStateDetail)
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(AppChromeStyle.tertiaryText)
          }
        }
      } else {
        ForEach(model.sections) { section in
          VStack(alignment: .leading, spacing: 5) {
            Text(section.title)
              .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .textCase(.uppercase)

            VStack(spacing: 0) {
              ForEach(section.rows) { row in
                GitPanelChangeRowView(row: row, model: model, dispatch: dispatch)
              }
            }
          }
        }
      }
    }
  }
}

private struct GitPanelChangeRowView: View {
  let row: GitPanelChangeRow
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      Button {
        if let request = model.request(forRowPath: row.path, actionID: "git.open_changes") {
          _ = dispatch(request)
        }
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text(row.title)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.primaryText)
            .lineLimit(2)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)

          HStack(spacing: 6) {
            Text(row.pendingTitle ?? row.statusTitle)
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(
                row.isPending ? AppChromeStyle.selectedText : AppChromeStyle.tertiaryText)

            if let detail = row.detail {
              Text(detail)
                .font(AppChromeStyle.bodyFont(size: 10))
                .foregroundStyle(AppChromeStyle.tertiaryText)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(.plain)
      .disabled(model.request(forRowPath: row.path, actionID: "git.open_changes") == nil)
      .pointingHandCursor()

      HStack(spacing: 4) {
        if row.canUnstage {
          rowButton(systemName: "minus.circle", actionID: "git.unstage_file", title: "Unstage")
        }
        if row.canStage {
          rowButton(systemName: "plus.circle", actionID: "git.stage_file", title: "Stage")
        }
      }
    }
    .padding(.vertical, 6)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }

  private func rowButton(systemName: String, actionID: ActionID, title: String) -> some View {
    GitPanelSmallButton(systemName: systemName, title: title) {
      if let request = model.request(forRowPath: row.path, actionID: actionID) {
        _ = dispatch(request)
      }
    }
    .disabled(model.request(forRowPath: row.path, actionID: actionID) == nil)
  }
}

private struct GitPanelCommitBox: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("Commit")
        .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .textCase(.uppercase)

      TextField(
        "Message",
        text: Binding(
          get: { model.commitDraft },
          set: { draft in updateCommitDraft(draft) }
        )
      )
      .textFieldStyle(.plain)
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.primaryText)
      .padding(.horizontal, 8)
      .frame(height: AppChromeStyle.controlHeight)
      .background(AppChromeStyle.regionRaisedFill)
      .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

      Button {
        if let request = model.request(for: "git.commit") {
          _ = dispatch(request)
        }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "checkmark.circle")
          Text("Commit")
            .lineLimit(1)
          Spacer(minLength: 0)
        }
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(
          model.isCommitEnabled ? AppChromeStyle.selectedText : AppChromeStyle.tertiaryText
        )
        .padding(.horizontal, 9)
        .frame(height: AppChromeStyle.controlHeight)
        .frame(maxWidth: .infinity)
        .background(
          model.isCommitEnabled ? AppChromeStyle.selectedFill : AppChromeStyle.disabledControlFill
        )
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
      }
      .buttonStyle(.plain)
      .disabled(!model.isCommitEnabled)
      .accessibilityLabel("Commit")
      .pointingHandCursor()
    }
  }
}

private struct GitPanelRecentHistory: View {
  let rows: [GitPanelHistoryRow]

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("History")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .textCase(.uppercase)

        ForEach(rows) { row in
          HStack(spacing: 7) {
            Text(row.hash)
              .font(.system(size: 10, design: .monospaced))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(1)
            Text(row.subject)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.primaryText)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
      }
    }
  }
}

private struct GitPanelStashPreviewView: View {
  let preview: GitPanelStashPreview?

  var body: some View {
    if let preview {
      VStack(alignment: .leading, spacing: 4) {
        Text("Stash")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .textCase(.uppercase)

        Text(preview.title)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)

        if let subject = preview.subject {
          Text(subject)
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .lineLimit(1)
        }
      }
    }
  }
}

private struct GitPanelPREntry: View {
  let title: String?
  let stateTitle: String?

  var body: some View {
    if let title, let stateTitle {
      HStack(spacing: 8) {
        Image(systemName: "arrow.triangle.pull")
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(title)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
        Spacer(minLength: 0)
        Text(stateTitle)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
      }
      .padding(.vertical, 4)
    }
  }
}

private struct GitPanelSmallButton: View {
  let systemName: String
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 12, weight: .semibold))
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(AppChromeStyle.secondaryText)
    .help(title)
    .accessibilityLabel(title)
    .pointingHandCursor()
  }
}
